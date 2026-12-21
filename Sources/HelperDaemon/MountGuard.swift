import DiskArbitration
import Foundation

/// Refuses macOS mounts of partitions the helper is working on. Between unmounting a
/// partition and closing it again, nothing else may mount it: two drivers writing one
/// NTFS volume at once would corrupt it.
public final class MountGuard: @unchecked Sendable {
    public struct Token: Sendable { let bsd: String; let id: Int }

    /// What the DiskArbitration callbacks see. Kept alive separately from the guard and
    /// released only after every callback already queued has run, so a late event never
    /// touches freed memory.
    private final class Holds: @unchecked Sendable {
        private let lock = NSLock()
        /// Who holds each BSD name: a token per hold, so a late release cannot cancel a newer hold.
        private var held: [String: Set<Int>] = [:]
        private var nextToken = 0

        func add(_ bsd: String) -> Token {
            lock.lock(); defer { lock.unlock() }
            nextToken += 1
            held[bsd, default: []].insert(nextToken)
            return Token(bsd: bsd, id: nextToken)
        }

        func remove(_ token: Token) {
            lock.lock(); defer { lock.unlock() }
            held[token.bsd]?.remove(token.id)
            if held[token.bsd]?.isEmpty == true { held[token.bsd] = nil }
        }

        func forget(_ bsd: String) { lock.lock(); held[bsd] = nil; lock.unlock() }

        func contains(_ bsd: String) -> Bool { lock.lock(); defer { lock.unlock() }; return held[bsd] != nil }
    }

    private let session: DASession
    private let queue = DispatchQueue(label: "ntfsmanager.mountguard")
    private let holds = Holds()
    private let context: UnsafeMutableRawPointer

    public init?() {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return nil }
        session = s
        context = Unmanaged.passRetained(holds).toOpaque()
        DARegisterDiskMountApprovalCallback(s, nil, { disk, context in
            guard let context, let bsd = DADiskGetBSDName(disk) else { return nil }
            let holds = Unmanaged<Holds>.fromOpaque(context).takeUnretainedValue()
            guard holds.contains(String(cString: bsd)) else { return nil }
            let dissenter = DADissenterCreate(kCFAllocatorDefault, DAReturn(kDAReturnBusy),
                                              "NTFS Manager is writing to this volume" as CFString)
            return Unmanaged.passRetained(dissenter)
        }, context)
        // A disk that is gone frees its name: macOS gives it to the next disk plugged in.
        DARegisterDiskDisappearedCallback(s, nil, { disk, context in
            guard let context, let bsd = DADiskGetBSDName(disk) else { return }
            Unmanaged<Holds>.fromOpaque(context).takeUnretainedValue().forget(String(cString: bsd))
        }, context)
        DASessionSetDispatchQueue(s, queue)
    }

    deinit {
        let context = context
        DASessionSetDispatchQueue(session, nil)
        // Callbacks run on `queue`; anything already queued runs before this release.
        queue.async { Unmanaged<Holds>.fromOpaque(context).release() }
    }

    /// The BSD name ("disk4s1") behind a device path, or nil for anything that is not a disk.
    static func bsdName(of path: String) -> String? {
        guard path.hasPrefix("/dev/") else { return nil }
        var name = String(path.dropFirst(5))
        if name.hasPrefix("rdisk") { name.removeFirst() }
        return name.hasPrefix("disk") ? name : nil
    }

    func hold(_ bsd: String) -> Token { holds.add(bsd) }

    func release(_ token: Token) { holds.remove(token) }

    func isHeld(_ bsd: String) -> Bool { holds.contains(bsd) }
}
