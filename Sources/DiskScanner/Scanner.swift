import Darwin
import Foundation
import os

struct ScanProgress {
    var files: Int64 = 0
    var folders: Int64 = 0
    var allocatedBytes: Int64 = 0
    var unreadable: Int64 = 0
}

struct ExtensionStat: Identifiable {
    let ext: String
    var allocatedSize: Int64
    var fileCount: Int64
    var id: String { ext }
    var displayName: String { ext.isEmpty ? "(no extension)" : "." + ext }
}

struct ScanResult {
    let root: FileNode
    let filesBySize: [FileNode]
    let extensions: [ExtensionStat]
    let progress: ScanProgress
    let duration: TimeInterval
}

/// Parallel directory walker built on getattrlistbulk(2): one syscall returns
/// name, type, sizes and mount status for a whole batch of entries.
final class VolumeScanner {
    private struct WorkItem {
        let node: FileNode
        let path: String
    }

    private final class WorkQueue {
        private let condition = NSCondition()
        private var items: [WorkItem] = []
        private var inFlight = 0
        private(set) var cancelled = false

        init(root: WorkItem) { items = [root] }

        func next() -> WorkItem? {
            condition.lock()
            defer { condition.unlock() }
            while items.isEmpty && inFlight > 0 && !cancelled { condition.wait() }
            if cancelled || items.isEmpty {
                condition.broadcast()
                return nil
            }
            inFlight += 1
            return items.removeLast()
        }

        func complete(adding newItems: [WorkItem]) {
            condition.lock()
            items.append(contentsOf: newItems)
            inFlight -= 1
            if !newItems.isEmpty || (inFlight == 0 && items.isEmpty) { condition.broadcast() }
            condition.unlock()
        }

        func cancel() {
            condition.lock()
            cancelled = true
            condition.broadcast()
            condition.unlock()
        }
    }

    private enum Attr {
        static let cmnName: UInt32 = 0x0000_0001
        static let cmnObjType: UInt32 = 0x0000_0008
        static let cmnModTime: UInt32 = 0x0000_0400
        static let cmnFileID: UInt32 = 0x0200_0000
        static let cmnError: UInt32 = 0x2000_0000
        static let cmnReturnedAttrs: UInt32 = 0x8000_0000
        static let dirMountStatus: UInt32 = 0x0000_0004
        static let fileLinkCount: UInt32 = 0x0000_0001
        static let fileTotalSize: UInt32 = 0x0000_0002
        static let fileAllocSize: UInt32 = 0x0000_0004
        static let mountPoint: UInt32 = 0x1
        static let mountTrigger: UInt32 = 0x2
        static let typeDirectory: UInt32 = 2
        static let typeSymlink: UInt32 = 5
    }

    let rootPath: String
    private let queue: WorkQueue
    private let root: FileNode
    private let progressState = OSAllocatedUnfairLock(initialState: ScanProgress())
    private let hardLinks = OSAllocatedUnfairLock(initialState: Set<UInt64>())

    init(rootPath: String) {
        self.rootPath = rootPath
        var st = stat()
        let modified = lstat(rootPath, &st) == 0 ? Int64(st.st_mtimespec.tv_sec) : 0
        root = FileNode(name: rootPath, parent: nil, modified: modified, flags: .directory)
        queue = WorkQueue(root: WorkItem(node: root, path: rootPath))
    }

    var progress: ScanProgress { progressState.withLock { $0 } }
    var isCancelled: Bool { queue.cancelled }

    func cancel() { queue.cancel() }

    /// Blocks until the walk finishes. Returns nil if cancelled.
    func run() -> ScanResult? {
        let start = Date()
        let workerCount = max(4, min(ProcessInfo.processInfo.activeProcessorCount * 2, 24))
        let group = DispatchGroup()
        for _ in 0..<workerCount {
            group.enter()
            let thread = Thread { [self] in
                worker()
                group.leave()
            }
            thread.stackSize = 1 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        group.wait()
        if queue.cancelled { return nil }

        var extensionTotals: [String: (Int64, Int64)] = [:]
        var files: [FileNode] = []
        files.reserveCapacity(Int(progress.files))
        aggregate(root, files: &files, extensions: &extensionTotals)
        files.sort { $0.allocatedSize > $1.allocatedSize }
        let extensions = extensionTotals
            .map { ExtensionStat(ext: $0.key, allocatedSize: $0.value.0, fileCount: $0.value.1) }
            .sorted { $0.allocatedSize > $1.allocatedSize }
        return ScanResult(root: root, filesBySize: files, extensions: extensions,
                          progress: progress, duration: Date().timeIntervalSince(start))
    }

    private func worker() {
        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        while let item = queue.next() {
            let subdirectories = scan(item, buffer: buffer, bufferSize: bufferSize)
            queue.complete(adding: subdirectories)
        }
    }

    private func scan(_ item: WorkItem, buffer: UnsafeMutableRawPointer, bufferSize: Int) -> [WorkItem] {
        let fd = open(item.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            item.node.flags.insert(.unreadable)
            progressState.withLock { $0.unreadable += 1 }
            return []
        }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = Attr.cmnReturnedAttrs | Attr.cmnError | Attr.cmnName | Attr.cmnObjType | Attr.cmnModTime | Attr.cmnFileID
        request.dirattr = Attr.dirMountStatus
        request.fileattr = Attr.fileLinkCount | Attr.fileTotalSize | Attr.fileAllocSize

        var children: [FileNode] = []
        var subdirectories: [WorkItem] = []
        var fileCount: Int64 = 0
        var bytes: Int64 = 0
        let parentPath = item.path.hasSuffix("/") ? item.path : item.path + "/"

        while !queue.cancelled {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count < 0 {
                if errno == EINTR { continue }
                item.node.flags.insert(.unreadable)
                break
            }
            if count == 0 { break }

            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                var field = entry + 4
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size

                var error: UInt32 = 0
                if returned.commonattr & Attr.cmnError != 0 {
                    error = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                var name = ""
                if returned.commonattr & Attr.cmnName != 0 {
                    let reference = field.loadUnaligned(as: attrreference_t.self)
                    name = String(cString: (field + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                    field += MemoryLayout<attrreference_t>.size
                }
                var objectType: UInt32 = 0
                if returned.commonattr & Attr.cmnObjType != 0 {
                    objectType = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                var modified: Int64 = 0
                if returned.commonattr & Attr.cmnModTime != 0 {
                    modified = field.loadUnaligned(as: Int64.self)
                    field += MemoryLayout<timespec>.size
                }
                var fileID: UInt64 = 0
                if returned.commonattr & Attr.cmnFileID != 0 {
                    fileID = field.loadUnaligned(as: UInt64.self)
                    field += 8
                }
                var mountStatus: UInt32 = 0
                if returned.dirattr & Attr.dirMountStatus != 0 {
                    mountStatus = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                var linkCount: UInt32 = 1
                if returned.fileattr & Attr.fileLinkCount != 0 {
                    linkCount = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                var logical: Int64 = 0
                if returned.fileattr & Attr.fileTotalSize != 0 {
                    logical = field.loadUnaligned(as: Int64.self)
                    field += 8
                }
                var allocated: Int64 = 0
                if returned.fileattr & Attr.fileAllocSize != 0 {
                    allocated = field.loadUnaligned(as: Int64.self)
                }
                entry += length

                if name.isEmpty { continue }
                if error != 0 {
                    children.append(FileNode(name: name, parent: item.node, flags: .unreadable))
                    continue
                }

                if objectType == Attr.typeDirectory {
                    if mountStatus & (Attr.mountPoint | Attr.mountTrigger) != 0 {
                        children.append(FileNode(name: name, parent: item.node, modified: modified, flags: [.directory, .mountPoint]))
                        continue
                    }
                    let child = FileNode(name: name, parent: item.node, modified: modified, flags: .directory)
                    children.append(child)
                    subdirectories.append(WorkItem(node: child, path: parentPath + name))
                } else {
                    if linkCount > 1 && fileID != 0 {
                        let firstSighting = hardLinks.withLock { $0.insert(fileID).inserted }
                        if !firstSighting { allocated = 0 }
                    }
                    let flags: FileNode.Flags = objectType == Attr.typeSymlink ? .symlink : []
                    children.append(FileNode(name: name, parent: item.node, logicalSize: logical,
                                             allocatedSize: allocated, modified: modified, flags: flags))
                    fileCount += 1
                    bytes += allocated
                }
            }
        }

        item.node.children = children
        let delta = ScanProgress(files: fileCount, folders: Int64(subdirectories.count), allocatedBytes: bytes)
        progressState.withLock {
            $0.files += delta.files
            $0.folders += delta.folders
            $0.allocatedBytes += delta.allocatedBytes
        }
        return subdirectories
    }

    private func aggregate(_ node: FileNode, files: inout [FileNode], extensions: inout [String: (Int64, Int64)]) {
        var logical: Int64 = 0
        var allocated: Int64 = 0
        var fileCount: Int64 = 0
        var folderCount: Int64 = 0
        for child in node.children {
            if child.isDirectory {
                aggregate(child, files: &files, extensions: &extensions)
                folderCount += child.folderCount + 1
                fileCount += child.fileCount
            } else if !child.flags.contains(.unreadable) {
                files.append(child)
                fileCount += 1
                extensions[child.fileExtension, default: (0, 0)].0 += child.allocatedSize
                extensions[child.fileExtension, default: (0, 0)].1 += 1
            }
            logical += child.logicalSize
            allocated += child.allocatedSize
        }
        node.logicalSize = logical
        node.allocatedSize = allocated
        node.fileCount = fileCount
        node.folderCount = folderCount
        node.children.sort { $0.allocatedSize > $1.allocatedSize }
    }
}
