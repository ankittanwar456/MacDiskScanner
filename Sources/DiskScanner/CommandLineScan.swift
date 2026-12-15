import Foundation

/// `DiskScanner --scan <path>` prints a summary without the UI; handy for benchmarking the scanner.
enum CommandLineScan {
    static func run(path: String) {
        var result: ScanResult?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = VolumeScanner(rootPath: path).run()
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.start()
        done.wait()
        guard let result else { return }
        let p = result.progress
        print("Scanned \(path) in \(Format.duration(result.duration))")
        print("Files: \(Format.count(p.files))  Folders: \(Format.count(p.folders))  Unreadable: \(p.unreadable)")
        print("Allocated: \(Format.bytes(result.root.allocatedSize))  Logical: \(Format.bytes(result.root.logicalSize))")
        print("\nTop folders:")
        for child in result.root.children.prefix(12) {
            print("  \(Format.bytes(child.allocatedSize).padding(toLength: 12, withPad: " ", startingAt: 0)) \(Format.count(child.fileCount).padding(toLength: 14, withPad: " ", startingAt: 0)) \(child.name)")
        }
        print("\nLargest files:")
        for file in result.filesBySize.prefix(10) {
            print("  \(Format.bytes(file.allocatedSize).padding(toLength: 12, withPad: " ", startingAt: 0)) \(file.path)")
        }
        print("\nTop extensions:")
        for ext in result.extensions.prefix(8) {
            print("  \(Format.bytes(ext.allocatedSize).padding(toLength: 12, withPad: " ", startingAt: 0)) \(ext.displayName) (\(ext.fileCount) files)")
        }
    }
}
