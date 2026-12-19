// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NTFSManager",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "HelperProtocol"),
        .testTarget(name: "HelperProtocolTests", dependencies: ["HelperProtocol"]),
    ]
)
