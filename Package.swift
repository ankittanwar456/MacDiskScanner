// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DiskScanner",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "DiskScanner",
            path: "Sources/DiskScanner",
            swiftSettings: [.unsafeFlags(["-Ounchecked"])]
        )
    ]
)
