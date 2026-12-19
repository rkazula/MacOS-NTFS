import Foundation
import HelperDaemon
import HelperProtocol

// ntfshelperd --uid <uid> --build-id <id> [--mkntfs <path>]
// Started by launchd as root; serves only the user who installed it.
var uid: uid_t?
var buildId = "dev"
var mkntfs = (CommandLine.arguments[0] as NSString).deletingLastPathComponent + "/ntfsmanager-mkntfs"
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--uid": uid = args.next().flatMap { uid_t($0) }
    case "--build-id": buildId = args.next() ?? buildId
    case "--mkntfs": mkntfs = args.next() ?? mkntfs
    default: break
    }
}
guard let uid, uid != 0 else {
    FileHandle.standardError.write(Data("usage: ntfshelperd --uid <non-root uid> --build-id <id>\n".utf8))
    exit(64)
}
let server = Server(socketPath: helperSocketPath, allowedUID: uid, policy: ExternalDiskPolicy(),
                    disks: DiskUtil(), buildId: buildId, mkntfsPath: mkntfs)
server.onBound = { path in
    chown(path, uid, 0)
    chmod(path, 0o600)
}
do { try server.run() } catch {
    FileHandle.standardError.write(Data("ntfshelperd: \(error)\n".utf8))
    exit(1)
}
