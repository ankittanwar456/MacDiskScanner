import AppKit
import CryptoKit

struct ReleaseInfo: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name, digest
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let body: String?
    let htmlURL: URL
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case body, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }

    var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }
}

enum UpdateError: LocalizedError {
    case noAsset, notInstalledAsApp, badResponse(Int), digestMismatch, invalidBundle(String), toolFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAsset: return "The release has no \(Updater.assetName) attached."
        case .notInstalledAsApp: return "DiskScanner isn't running from an .app bundle, so it can't replace itself."
        case .badResponse(let code): return "GitHub answered with HTTP \(code)."
        case .digestMismatch: return "The download doesn't match the checksum GitHub published for it."
        case .invalidBundle(let reason): return "The downloaded app failed validation: \(reason)."
        case .toolFailed(let tool): return "\(tool) failed while preparing the update."
        }
    }
}

@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    static let repository = "ankittanwar456/MacDiskScanner"
    nonisolated static let assetName = "DiskScanner.zip"
    static let bundleIdentifier = "local.diskscanner.app"

    private static let autoCheckKey = "CheckForUpdatesAutomatically"
    private static let lastCheckKey = "LastUpdateCheck"
    private static let skippedVersionKey = "SkippedUpdateVersion"

    @Published private(set) var isBusy = false
    private var isInstalling = false
    @Published var checksAutomatically: Bool {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: Self.autoCheckKey) }
    }

    private init() {
        checksAutomatically = UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func checkOnLaunchIfDue() {
        guard checksAutomatically else { return }
        if let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date, Date().timeIntervalSince(last) < 86_400 {
            return
        }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let release = try await fetchLatestRelease()
                UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
                guard Self.isVersion(release.version, newerThan: currentVersion) else {
                    if userInitiated { showUpToDate() }
                    return
                }
                if !userInitiated, UserDefaults.standard.string(forKey: Self.skippedVersionKey) == release.version { return }
                if offer(release, userInitiated: userInitiated) {
                    try await install(release)
                }
            } catch {
                if userInitiated || isInstalling { showFailure(error) }
            }
            isInstalling = false
        }
    }

    private func fetchLatestRelease() async throws -> ReleaseInfo {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DiskScanner/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError.badResponse(status) }
        return try JSONDecoder().decode(ReleaseInfo.self, from: data)
    }

    private func offer(_ release: ReleaseInfo, userInitiated: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = "DiskScanner \(release.version) is available"
        var notes = (release.body ?? "").replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > 700 { notes = String(notes.prefix(700)) + "…" }
        alert.informativeText = "You have version \(currentVersion). Install the update now? DiskScanner will relaunch."
            + (notes.isEmpty ? "" : "\n\n" + notes)
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        if !userInitiated { alert.addButton(withTitle: "Skip This Version") }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(release.version, forKey: Self.skippedVersionKey)
            return false
        default:
            return false
        }
    }

    private func install(_ release: ReleaseInfo) async throws {
        isInstalling = true
        guard let asset = release.assets.first(where: { $0.name == Self.assetName }) else { throw UpdateError.noAsset }
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { throw UpdateError.notInstalledAsApp }

        let (download, response) = try await URLSession.shared.download(from: asset.browserDownloadURL)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError.badResponse(status) }

        // Staging on the app's own volume lets replaceItemAt swap bundles with a rename.
        let workDir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: appURL, create: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let zipURL = workDir.appendingPathComponent(Self.assetName)
        try FileManager.default.moveItem(at: download, to: zipURL)

        if let digest = asset.digest, digest.hasPrefix("sha256:") {
            let actual = SHA256.hash(data: try Data(contentsOf: zipURL)).map { String(format: "%02x", $0) }.joined()
            guard actual == digest.dropFirst("sha256:".count).lowercased() else { throw UpdateError.digestMismatch }
        }

        let extracted = workDir.appendingPathComponent("extracted")
        try await Self.run("/usr/bin/ditto", ["-x", "-k", zipURL.path, extracted.path])
        let newApp = extracted.appendingPathComponent("DiskScanner.app")
        guard let bundle = Bundle(url: newApp) else { throw UpdateError.invalidBundle("no DiskScanner.app in the archive") }
        guard bundle.bundleIdentifier == Self.bundleIdentifier else {
            throw UpdateError.invalidBundle("unexpected bundle identifier \(bundle.bundleIdentifier ?? "none")")
        }
        let newVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        guard newVersion == release.version else {
            throw UpdateError.invalidBundle("it reports version \(newVersion ?? "none"), not \(release.version)")
        }
        try await Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        try? await Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

        _ = try FileManager.default.replaceItemAt(appURL, withItemAt: newApp)
        try relaunch(appURL)
    }

    private func relaunch(_ appURL: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", appURL.path]
        try waiter.run()
        NSApp.terminate(nil)
    }

    private func showUpToDate() {
        let alert = NSAlert()
        alert.messageText = "DiskScanner is up to date"
        alert.informativeText = "Version \(currentVersion) is the latest release."
        alert.runModal()
    }

    private func showFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = isInstalling ? "The update couldn't be installed" : "Couldn't check for updates"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Releases Page")
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.open(URL(string: "https://github.com/\(Self.repository)/releases")!)
        }
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw UpdateError.toolFailed((tool as NSString).lastPathComponent) }
        }.value
    }

    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
