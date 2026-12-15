import AppKit

struct VolumeInfo: Identifiable, Hashable {
    let url: URL
    let name: String
    let totalCapacity: Int64
    let availableCapacity: Int64
    let isInternal: Bool
    let isRemovable: Bool
    let isNetwork: Bool

    var id: String { url.path }
    var path: String { url.path }
    var usedCapacity: Int64 { max(0, totalCapacity - availableCapacity) }
    var usedFraction: Double { totalCapacity > 0 ? Double(usedCapacity) / Double(totalCapacity) : 0 }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: path) }

    var kindDescription: String {
        if path == "/" { return "Startup disk" }
        if isNetwork { return "Network volume" }
        if isRemovable || !isInternal { return "External volume" }
        return "Internal volume"
    }

    static func mounted() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityKey, .volumeIsInternalKey,
                                      .volumeIsRemovableKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            return VolumeInfo(
                url: url,
                name: values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent,
                totalCapacity: Int64(total),
                availableCapacity: Int64(values.volumeAvailableCapacity ?? 0),
                isInternal: values.volumeIsInternal ?? false,
                isRemovable: values.volumeIsRemovable ?? false,
                isNetwork: !(values.volumeIsLocal ?? true)
            )
        }
        .sorted { ($0.path == "/" ? 0 : 1, $0.name) < ($1.path == "/" ? 0 : 1, $1.name) }
    }

    static func containing(path: String) -> VolumeInfo? {
        mounted().filter { path == $0.path || path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }
            .max { $0.path.count < $1.path.count }
    }
}

enum Permissions {
    /// TCC-protected files only open when the app has Full Disk Access.
    static var hasFullDiskAccess: Bool {
        let home = NSHomeDirectory()
        let probes = ["/Library/Application Support/com.apple.TCC/TCC.db",
                      home + "/Library/Safari/Bookmarks.plist",
                      home + "/Library/Application Support/com.apple.TCC/TCC.db"]
        for probe in probes {
            let fd = open(probe, O_RDONLY)
            if fd >= 0 { close(fd); return true }
        }
        return false
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
