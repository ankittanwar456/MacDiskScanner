import Foundation

if let flag = CommandLine.arguments.firstIndex(of: "--scan") {
    let path = CommandLine.arguments.count > flag + 1 ? CommandLine.arguments[flag + 1] : "/"
    CommandLineScan.run(path: path)
    exit(0)
}

DiskScannerApp.main()
