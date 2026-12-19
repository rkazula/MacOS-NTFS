import Foundation
import HelperDaemon
import NTFSCore

// Development helper: speaks the real protocol as the current user, but serves disk
// images instead of devices. Never installed; see scripts/dev-demo.sh.
//   ntfsm-devhelper --socket <path> --build-id <id> --mkntfs <path> --image <name>=<path>
struct ImagePolicy: DevicePolicy {
    let images: [String: String]
    func resolve(_ device: String) -> String? { images[device] }
}

struct NoDiskTool: DiskTool {
    func unmount(_ device: String) throws {}
    func eject(_ wholeDisk: String) throws {}
    func unmountDisk(_ wholeDisk: String) throws {}
    func partition(_ wholeDisk: String, scheme: PartitionScheme) throws -> String { throw VolumeError.invalid }
    func sizeBytes(_ wholeDisk: String) throws -> UInt64 { 0 }
}

var socket = "/tmp/ntfsm-dev.sock", buildId = "dev", mkntfs = "", images: [String: String] = [:]
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--socket": socket = args.next() ?? socket
    case "--build-id": buildId = args.next() ?? buildId
    case "--mkntfs": mkntfs = args.next() ?? mkntfs
    case "--image":
        let parts = (args.next() ?? "").split(separator: "=", maxSplits: 1).map(String.init)
        if parts.count == 2 { images[parts[0]] = parts[1] }
    default: break
    }
}
let server = Server(socketPath: socket, allowedUID: getuid(), policy: ImagePolicy(images: images),
                    disks: NoDiskTool(), buildId: buildId, mkntfsPath: mkntfs)
try server.run()
