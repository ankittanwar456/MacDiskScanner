import AppKit
import Combine

enum SelectionSource { case tree, files, treemap, other }

enum BrowserMode: String, CaseIterable, Identifiable {
    case tree = "Tree View"
    case files = "File View"
    var id: String { rawValue }
}

enum RemovalMode { case trash, permanent }

/// Kept apart from ScanModel so mouse movement over the treemap only redraws the status bar.
@MainActor
final class HoverState: ObservableObject {
    @Published var node: FileNode?
}

@MainActor
final class ScanModel: ObservableObject {
    @Published var volumes: [VolumeInfo] = VolumeInfo.mounted()
    @Published private(set) var isScanning = false
    @Published private(set) var isRemoving = false
    @Published private(set) var progress = ScanProgress()
    @Published private(set) var scanStartedAt: Date?
    @Published private(set) var scanTargetPath: String?
    @Published private(set) var scanVolume: VolumeInfo?
    @Published private(set) var root: FileNode?
    @Published private(set) var filesBySize: [FileNode] = []
    @Published private(set) var extensions: [ExtensionStat] = []
    @Published private(set) var extensionColors: [String: RGB] = [:]
    @Published private(set) var scanDuration: TimeInterval = 0
    @Published private(set) var lastProgress = ScanProgress()
    /// Bumped whenever the tree changes shape (deletions) so AppKit views reload.
    @Published private(set) var revision = 0
    @Published var treemapRoot: FileNode?
    @Published private(set) var selection: [FileNode] = []
    @Published var highlightedExtension: String?
    @Published var browserMode: BrowserMode = .tree
    @Published var hasFullDiskAccess = Permissions.hasFullDiskAccess

    let hover = HoverState()
    private(set) var selectionSource: SelectionSource = .other
    private var scanner: VolumeScanner?
    private var progressTimer: Timer?
    private var extensionTotals: [String: ExtensionStat] = [:]
    // Removed nodes stay referenced until the next scan: AppKit views may still hold them briefly.
    private var graveyard: [FileNode] = []

    var hasResults: Bool { root != nil }
    var primarySelection: FileNode? { selection.last }

    // MARK: Scanning

    func refreshVolumes() {
        volumes = VolumeInfo.mounted()
        hasFullDiskAccess = Permissions.hasFullDiskAccess
    }

    func scan(path: String) {
        cancelScan()
        clearResults()
        let scanner = VolumeScanner(rootPath: path)
        self.scanner = scanner
        scanTargetPath = path
        scanVolume = VolumeInfo.containing(path: path)
        scanStartedAt = Date()
        progress = ScanProgress()
        isScanning = true

        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.progress = scanner.progress }
        }
        let thread = Thread { [weak self] in
            let result = scanner.run()
            DispatchQueue.main.async { self?.finishScan(result, from: scanner) }
        }
        thread.stackSize = 64 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func rescan() {
        guard let path = scanTargetPath else { return }
        scan(path: path)
    }

    func cancelScan() {
        scanner?.cancel()
        scanner = nil
        progressTimer?.invalidate()
        progressTimer = nil
        isScanning = false
    }

    func closeResults() {
        cancelScan()
        clearResults()
        scanTargetPath = nil
        refreshVolumes()
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder or volume to scan"
        if panel.runModal() == .OK, let url = panel.url { scan(path: url.path) }
    }

    private func clearResults() {
        root = nil
        treemapRoot = nil
        filesBySize = []
        extensions = []
        extensionTotals = [:]
        extensionColors = [:]
        selection = []
        highlightedExtension = nil
        hover.node = nil
        graveyard = []
    }

    private func finishScan(_ result: ScanResult?, from finished: VolumeScanner) {
        guard finished === scanner else { return }
        progressTimer?.invalidate()
        progressTimer = nil
        scanner = nil
        isScanning = false
        guard let result else { return }

        if let volume = scanVolume, volume.path == result.root.name {
            appendUnscannedSpace(to: result.root, volumeUsed: volume.usedCapacity)
        }
        root = result.root
        treemapRoot = result.root
        filesBySize = result.filesBySize
        extensions = result.extensions
        extensionTotals = Dictionary(uniqueKeysWithValues: result.extensions.map { ($0.ext, $0) })
        extensionColors = ExtensionPalette.assign(result.extensions)
        scanDuration = result.duration
        lastProgress = result.progress
        progress = result.progress
        revision += 1
        select([result.root], from: .other)
    }

    /// Space the volume reports as used but the walk could not see: other APFS volumes in the
    /// container, local snapshots, and folders blocked by privacy protection.
    private func appendUnscannedSpace(to root: FileNode, volumeUsed: Int64) {
        let missing = volumeUsed - root.allocatedSize
        guard missing > 64 << 20 else { return }
        let node = FileNode(name: "<Unscanned: system, snapshots & protected files>", parent: root,
                            logicalSize: missing, allocatedSize: missing, flags: .synthetic)
        root.children.append(node)
        root.allocatedSize += missing
        root.logicalSize += missing
        root.children.sort { $0.allocatedSize > $1.allocatedSize }
    }

    // MARK: Selection & navigation

    func select(_ nodes: [FileNode], from source: SelectionSource) {
        guard nodes != selection else { return }
        selectionSource = source
        selection = nodes
    }

    func zoom(into node: FileNode) {
        let target = node.isDirectory ? node : node.parent
        guard let target, target.allocatedSize > 0 else { return }
        treemapRoot = target
    }

    func zoomOut() {
        if let parent = treemapRoot?.parent { treemapRoot = parent }
    }

    func zoomToTop() { treemapRoot = root }

    func color(for node: FileNode) -> RGB {
        if node.isSynthetic { return .unscanned }
        let ext = node.fileExtension
        if let highlightedExtension, highlightedExtension != ext { return .dimmed }
        return extensionColors[ext] ?? .gray
    }

    // MARK: File actions

    func reveal(_ nodes: [FileNode]) {
        let urls = nodes.filter { !$0.isSynthetic }.map(\.url)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    func open(_ node: FileNode) {
        guard !node.isSynthetic else { return }
        NSWorkspace.shared.open(node.url)
    }

    func copyPaths(_ nodes: [FileNode]) {
        let text = nodes.filter { !$0.isSynthetic }.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func canRemove(_ nodes: [FileNode]) -> Bool { !removableTargets(nodes).isEmpty && !isRemoving }

    func remove(_ nodes: [FileNode], mode: RemovalMode) {
        let targets = removableTargets(nodes)
        guard !targets.isEmpty, !isRemoving else { NSSound.beep(); return }
        guard confirmRemoval(of: targets, mode: mode) else { return }
        performRemoval(of: targets, mode: mode)
    }

    func canRemoveContents(of nodes: [FileNode]) -> Bool { !contentTargets(of: nodes).isEmpty && !isRemoving }

    func removeContents(of nodes: [FileNode], mode: RemovalMode) {
        let folders = emptiableFolders(nodes)
        let targets = contentTargets(of: nodes)
        guard !targets.isEmpty, !isRemoving else { NSSound.beep(); return }
        let subject = folders.count == 1 ? "the contents of “\(folders[0].name)”" : "the contents of \(folders.count) folders"
        guard confirmRemoval(of: targets, mode: mode, subject: subject, alwaysAsk: true) else { return }
        performRemoval(of: targets, mode: mode)
    }

    private func performRemoval(of targets: [FileNode], mode: RemovalMode) {

        let jobs = targets.map { ($0, $0.url) }
        let urls = jobs.map(\.1)
        isRemoving = true
        DispatchQueue.global(qos: .userInitiated).async {
            let outcomes: [Error?] = urls.map { url in
                do {
                    if mode == .trash {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    } else {
                        try FileManager.default.removeItem(at: url)
                    }
                    return nil
                } catch {
                    return error
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.applyRemoval(jobs: jobs, outcomes: outcomes) }
            }
        }
    }

    private func applyRemoval(jobs: [(FileNode, URL)], outcomes: [Error?]) {
        isRemoving = false
        var failures: [String] = []
        var removedAny = false
        for ((node, url), error) in zip(jobs, outcomes) {
            if let error {
                failures.append("\(url.path)\n    \(error.localizedDescription)")
            } else {
                detach(node)
                removedAny = true
            }
        }
        if removedAny {
            filesBySize.removeAll { $0.isDeleted }
            extensions = extensionTotals.values.filter { $0.fileCount > 0 }.sorted { $0.allocatedSize > $1.allocatedSize }
            if let zoomed = treemapRoot, zoomed.isDeleted || zoomed.allocatedSize <= 0 {
                var candidate = zoomed.parent
                while let c = candidate, c.isDeleted || c.allocatedSize <= 0 { candidate = c.parent }
                treemapRoot = candidate ?? root
            }
            let survivors = selection.filter { !$0.isDeleted }
            selection = survivors.isEmpty ? (jobs.first?.0.parent.map { [$0] } ?? []) : survivors
            selectionSource = .other
            hover.node = nil
            revision += 1
        }
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(failures.count) item\(failures.count == 1 ? "" : "s") could not be removed"
            alert.informativeText = failures.prefix(8).joined(separator: "\n\n")
                + (failures.count > 8 ? "\n\n…and \(failures.count - 8) more" : "")
                + "\n\nSystem-protected files can't be removed, and some folders need Full Disk Access."
            alert.runModal()
        }
    }

    private func detach(_ node: FileNode) {
        markDeleted(node)
        graveyard.append(node)
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        let files = node.isDirectory ? node.fileCount : 1
        let folders = node.isDirectory ? node.folderCount + 1 : 0
        var ancestor: FileNode? = parent
        while let current = ancestor {
            current.allocatedSize -= node.allocatedSize
            current.logicalSize -= node.logicalSize
            current.fileCount -= files
            current.folderCount -= folders
            current.children.sort { $0.allocatedSize > $1.allocatedSize }
            ancestor = current.parent
        }
    }

    private func markDeleted(_ node: FileNode) {
        node.flags.insert(.deleted)
        if node.isDirectory {
            for child in node.children { markDeleted(child) }
        } else if !node.isSynthetic {
            let ext = node.fileExtension
            extensionTotals[ext]?.allocatedSize -= node.allocatedSize
            extensionTotals[ext]?.fileCount -= 1
        }
    }

    private func removableTargets(_ nodes: [FileNode]) -> [FileNode] {
        let candidates = nodes.filter { node in
            !node.isSynthetic && !node.isDeleted && node.parent != nil && !Self.isProtected(node.path)
        }
        let set = Set(candidates)
        return candidates.filter { node in !node.ancestors.contains { set.contains($0) } }
    }

    private func emptiableFolders(_ nodes: [FileNode]) -> [FileNode] {
        nodes.filter { node in
            node.isDirectory && !node.isSynthetic && !node.isDeleted && !node.children.isEmpty
                && (!Self.isProtected(node.path) || Self.emptiablePersonalFolders.contains(node.path))
        }
    }

    private func contentTargets(of nodes: [FileNode]) -> [FileNode] {
        removableTargets(emptiableFolders(nodes).flatMap(\.children))
    }

    // Protected from deletion themselves, but emptying them is a normal cleanup.
    private static let emptiablePersonalFolders: Set<String> = {
        let home = NSHomeDirectory()
        return Set(["/Desktop", "/Documents", "/Downloads", "/Pictures", "/Movies", "/Music"].map { home + $0 })
    }()

    private static let protectedPaths: Set<String> = {
        let home = NSHomeDirectory()
        var paths: Set<String> = ["/", "/System", "/Library", "/Applications", "/Users", "/private", "/usr", "/bin",
                                  "/sbin", "/var", "/etc", "/opt", "/cores", "/Volumes", "/tmp", "/dev", "/home",
                                  "/private/var", "/private/etc", "/private/tmp", "/System/Volumes/Data"]
        for folder in ["", "/Library", "/Desktop", "/Documents", "/Downloads", "/Pictures", "/Movies", "/Music",
                       "/Applications", "/Library/Application Support", "/Library/Preferences"] {
            paths.insert(home + folder)
        }
        return paths
    }()

    static func isProtected(_ path: String) -> Bool {
        protectedPaths.contains(path) || VolumeInfo.mounted().contains { $0.path == path }
    }

    private func confirmRemoval(of targets: [FileNode], mode: RemovalMode, subject: String? = nil, alwaysAsk: Bool = false) -> Bool {
        let total = targets.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let itemCount = targets.count == 1 ? "1 item" : "\(Format.count(Int64(targets.count))) items"
        let subject = subject ?? (targets.count == 1 ? "“\(targets[0].name)”" : itemCount)
        let alert = NSAlert()
        switch mode {
        case .trash:
            let suppressKey = "SkipTrashConfirmation"
            if !alwaysAsk, UserDefaults.standard.bool(forKey: suppressKey) { return true }
            alert.messageText = "Move \(subject) to the Trash?"
            alert.informativeText = "\(itemCount) (\(Format.bytes(total))) will be moved to the Trash. You can put them back from the Trash until you empty it."
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = !alwaysAsk
            alert.suppressionButton?.title = "Don't ask again for Move to Trash"
            let confirmed = alert.runModal() == .alertFirstButtonReturn
            if confirmed, alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: suppressKey)
            }
            return confirmed
        case .permanent:
            alert.alertStyle = .critical
            alert.messageText = "Permanently delete \(subject)?"
            let list = targets.prefix(6).map { "• " + $0.path }.joined(separator: "\n")
            alert.informativeText = "\(itemCount) (\(Format.bytes(total))) will be deleted immediately. This can't be undone.\n\n" + list
                + (targets.count > 6 ? "\n…and \(targets.count - 6) more" : "")
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.buttons[0].hasDestructiveAction = true
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
}
