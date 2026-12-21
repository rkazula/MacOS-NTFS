// swift-tools-version: 6.0
import PackageDescription

let root = Context.packageDirectory
let engine = "\(root)/build/engine"   // produced by scripts/build-engine.sh

let package = Package(
    name: "NTFSManager",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CNTFSShim",
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .unsafeFlags(["-I\(engine)/include/ntfs-3g", "-Wno-unused-function"]),
            ],
            linkerSettings: [
                .unsafeFlags(["\(engine)/lib/libntfs-3g.a"]),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(name: "NTFSCore", dependencies: ["CNTFSShim"]),
        .target(name: "HelperProtocol"),
        .target(name: "HelperDaemon", dependencies: ["NTFSCore", "HelperProtocol"]),
        .executableTarget(name: "ntfshelperd", dependencies: ["HelperDaemon"]),
        .target(name: "AppCore", dependencies: ["HelperProtocol"]),
        // Development only, never bundled: serves disk images as the current user.
        .executableTarget(name: "ntfsm-devhelper", dependencies: ["HelperDaemon"]),
        .executableTarget(name: "NTFSManager", dependencies: ["AppCore", "HelperProtocol"]),
        .testTarget(name: "AppCoreTests", dependencies: ["AppCore", "HelperDaemon", "TestSupport"]),
        .target(name: "TestSupport", dependencies: ["HelperProtocol", "CTestSupport"], path: "Tests/Support"),
        .target(
            name: "CTestSupport",
            dependencies: ["CNTFSShim"],
            path: "Tests/CSupport",
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .unsafeFlags(["-I\(engine)/include/ntfs-3g"]),
            ]
        ),
        .testTarget(name: "HelperDaemonTests", dependencies: ["HelperDaemon", "TestSupport"]),
        .testTarget(name: "HelperProtocolTests", dependencies: ["HelperProtocol", "TestSupport"]),
        .testTarget(name: "NTFSCoreTests", dependencies: ["CNTFSShim", "NTFSCore", "TestSupport"]),
    ],
    swiftLanguageModes: [.v5]
)
