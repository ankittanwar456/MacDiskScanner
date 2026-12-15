import Foundation

final class FileNode {
    struct Flags: OptionSet {
        let rawValue: UInt8
        static let directory = Flags(rawValue: 1 << 0)
        static let symlink = Flags(rawValue: 1 << 1)
        static let unreadable = Flags(rawValue: 1 << 2)
        static let mountPoint = Flags(rawValue: 1 << 3)
        static let synthetic = Flags(rawValue: 1 << 4)
        static let deleted = Flags(rawValue: 1 << 5)
    }

    let name: String
    // The root owns the whole tree; unowned(unsafe) avoids per-node refcount/side-table cost on millions of nodes.
    unowned(unsafe) var parent: FileNode?
    var children: [FileNode] = []
    var logicalSize: Int64
    var allocatedSize: Int64
    var fileCount: Int64 = 0
    var folderCount: Int64 = 0
    var modified: Int64
    var flags: Flags

    init(name: String, parent: FileNode?, logicalSize: Int64 = 0, allocatedSize: Int64 = 0, modified: Int64 = 0, flags: Flags) {
        self.name = name
        self.parent = parent
        self.logicalSize = logicalSize
        self.allocatedSize = allocatedSize
        self.modified = modified
        self.flags = flags
    }

    var isDirectory: Bool { flags.contains(.directory) }
    var isSynthetic: Bool { flags.contains(.synthetic) }
    var isDeleted: Bool { flags.contains(.deleted) }

    /// Absolute path; the root node's name holds its full path.
    var path: String {
        guard let parent else { return name }
        let parentPath = parent.path
        return parentPath.hasSuffix("/") ? parentPath + name : parentPath + "/" + name
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    var fileExtension: String {
        guard !isDirectory, !isSynthetic, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let ext = name[name.index(after: dot)...]
        return ext.count > 12 ? "" : ext.lowercased()
    }

    var modifiedDate: Date? { modified > 0 ? Date(timeIntervalSince1970: TimeInterval(modified)) : nil }

    var depth: Int {
        var d = 0
        var n = parent
        while let p = n { d += 1; n = p.parent }
        return d
    }

    var ancestors: [FileNode] {
        var result: [FileNode] = []
        var n = parent
        while let p = n { result.append(p); n = p.parent }
        return result
    }

    func isDescendant(of other: FileNode) -> Bool {
        var n: FileNode? = self
        while let c = n { if c === other { return true }; n = c.parent }
        return false
    }

    /// Follows the largest child down to a file; used to colour tiny folder rectangles.
    var dominantLeaf: FileNode {
        var n = self
        while let first = n.children.first { n = first }
        return n
    }
}

extension FileNode: Hashable {
    static func == (lhs: FileNode, rhs: FileNode) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
