import Foundation
import HelperProtocol
import NTFSCore

/// The privileged helper: accepts requests on a Unix socket and is the only
/// component that opens devices.
public final class Server: @unchecked Sendable {
    private let socketPath: String
    private let allowedUID: uid_t
    private let policy: DevicePolicy
    private let disks: DiskTool
    private let idleClose: TimeInterval
    private let buildId: String
    private let mkntfsPath: String
    private let lock = NSLock()
    private var sessions: [String: VolumeSession] = [:]
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var listener: Int32 = -1
    private var stopped = false
    /// Called after the socket is bound, before accepting (used to set its owner and mode).
    public var onBound: ((String) -> Void)?

    private let mountGuard: MountGuard?

    public init(socketPath: String, allowedUID: uid_t, policy: DevicePolicy, disks: DiskTool,
                idleClose: TimeInterval = 2, buildId: String, mkntfsPath: String,
                mountGuard: MountGuard? = MountGuard()) {
        self.mountGuard = mountGuard
        self.socketPath = socketPath
        self.allowedUID = allowedUID
        self.policy = policy
        self.disks = disks
        self.idleClose = idleClose
        self.buildId = buildId
        self.mkntfsPath = mkntfsPath
    }

    /// Binds and serves on background threads.
    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        listener = try listenUnix(path: socketPath)
        chmod(socketPath, 0o600)
        onBound?(socketPath)
        let fd = listener
        Thread.detachNewThread { [self] in acceptLoop(fd) }
    }

    public func run() throws -> Never {
        try start()
        while true { sleep(3600) }
    }

    /// Stops accepting, drops connections and flushes every open volume.
    public func stop() {
        lock.lock()
        stopped = true
        let fd = listener
        listener = -1
        let conns = Array(connections.values), open = Array(sessions.values)
        connections = [:]
        sessions = [:]
        lock.unlock()
        if fd >= 0 { close(fd) }
        unlink(socketPath)
        conns.forEach { $0.cancelAll(); $0.channel.close() }
        open.forEach { $0.close() }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            let conn = Connection(channel: Channel(fd: client))
            guard (try? conn.channel.peerUID) == allowedUID else { conn.channel.close(); continue }
            lock.lock()
            if stopped { lock.unlock(); conn.channel.close(); return }
            connections[ObjectIdentifier(conn)] = conn
            lock.unlock()
            Thread.detachNewThread { [self] in serve(conn) }
        }
    }

    private func serve(_ conn: Connection) {
        defer {
            conn.cancelAll() // a vanished client must not leave a transfer running
            conn.channel.close()
            lock.lock(); connections[ObjectIdentifier(conn)] = nil; lock.unlock()
        }
        while true {
            guard let (req, fd) = try? conn.channel.receive(Request.self) else { return }
            handle(req, fd: fd, on: conn)
        }
    }

    // MARK: - Requests

    private func handle(_ req: Request, fd passed: Int32?, on conn: Connection) {
        // Only transfers use a descriptor; anything else sent along is closed right away
        // so it cannot pile up in this process.
        var fd = passed
        if let extra = passed, req.op != .upload, req.op != .download {
            close(extra)
            fd = nil
        }
        func reply(_ r: Response) { try? conn.channel.send(r) }
        func fail(_ code: ErrorCode, _ message: String? = nil) {
            if let fd { close(fd) }
            reply(Response(id: req.id, ok: false, error: code, message: message))
        }

        switch req.op {
        case .hello:
            var r = Response(id: req.id, ok: true)
            r.buildId = buildId
            if let fd { close(fd) }
            return reply(r)
        case .cancel:
            if let target = req.targetId { conn.cancel(target) }
            if let fd { close(fd) }
            return reply(Response(id: req.id, ok: true))
        default:
            break
        }

        guard let device = req.device else { return fail(.badRequest, "missing device") }
        // Checked on every request: a device name can come to mean a different disk.
        guard let devicePath = policy.resolve(device) else {
            dropSession(device)
            return fail(.notAllowed)
        }

        if req.op == .format {
            guard let label = req.label, WindowsName.isValidLabel(label) else { return fail(.badRequest, "bad label") }
            guard wholeDisk(of: device) == device else { return fail(.badRequest, "format needs a whole disk") }
            let whenIdle = { [self] in
                // Checked again at the last moment: the name must still mean the same disk.
                guard policy.resolve(device) == devicePath else {
                    return reply(Response(id: req.id, ok: false, error: .notAllowed))
                }
                do {
                    let part = try Formatter(disks: disks, mkntfsPath: mkntfsPath)
                        .format(wholeDisk: device, devicePath: devicePath, label: label)
                    var r = Response(id: req.id, ok: true)
                    r.device = part
                    reply(r)
                } catch {
                    reply(Response(id: req.id, ok: false, error: Self.code(for: error, devicePath: devicePath)))
                }
            }
            // Nothing may hold the disk or its partitions open while it is repartitioned.
            return closeSessions(onDisk: device, then: whenIdle)
        }

        if req.op == .eject {
            if let fd { close(fd) }
            let finish = { [self] in
                do {
                    try disks.eject(wholeDisk(of: device))
                    reply(Response(id: req.id, ok: true))
                } catch {
                    reply(Response(id: req.id, ok: false, error: Self.code(for: error, devicePath: devicePath)))
                }
            }
            return closeSessions(onDisk: device, then: finish)
        }

        if req.op == .repair {
            return session(for: device).repair(path: devicePath) { error in
                if let error {
                    reply(Response(id: req.id, ok: false, error: Self.code(for: error, devicePath: devicePath)))
                } else {
                    reply(Response(id: req.id, ok: true))
                }
            }
        }

        // Everything below works inside the volume.
        let needsPath: Set<Op> = [.list, .mkdir, .rename, .remove, .upload, .download]
        var path = ""
        if needsPath.contains(req.op) {
            guard let p = req.path, p.hasPrefix("/") else { return fail(.badRequest, "missing path") }
            path = p
        }
        let work: (Volume) throws -> Response
        switch req.op {
        case .info:
            work = { v in
                let i = try v.info()
                var r = Response(id: req.id, ok: true)
                r.info = VolumeInfoDTO(label: i.label, totalBytes: i.totalBytes, freeBytes: i.freeBytes)
                return r
            }
        case .list:
            work = { v in
                var r = Response(id: req.id, ok: true)
                r.entries = try v.list(path).map {
                    EntryDTO(name: $0.name, isDirectory: $0.isDirectory, size: $0.size,
                             modified: $0.modified.timeIntervalSince1970)
                }
                return r
            }
        case .mkdir:
            if WindowsName.problem(inPath: path) != nil { return fail(.invalidName) }
            work = { v in try v.makeDirectory(path); try v.sync(); return Response(id: req.id, ok: true) }
        case .rename:
            guard let to = req.newPath, to.hasPrefix("/"), path != "/" else { return fail(.badRequest) }
            if WindowsName.problem(inPath: to) != nil { return fail(.invalidName) }
            work = { v in try v.rename(path, to: to); try v.sync(); return Response(id: req.id, ok: true) }
        case .remove:
            guard path != "/" else { return fail(.badRequest, "cannot remove the root") }
            work = { v in
                defer { try? v.sync() }
                try v.remove(path, isCancelled: { conn.isCancelled(req.id) })
                return Response(id: req.id, ok: true)
            }
        case .upload, .download:
            guard let fd else { return fail(.badRequest, "missing descriptor") }
            if req.op == .upload, WindowsName.problem(inPath: path) != nil { return fail(.invalidName) }
            let throttle = ProgressThrottle { bytes in
                var r = Response(id: req.id)
                r.progressBytes = bytes
                reply(r)
            }
            let upload = req.op == .upload
            let size = req.size ?? 0, replace = req.replace ?? false
            let modified = req.modified.map { Date(timeIntervalSince1970: $0) }
            work = { v in
                defer { close(fd) }
                if upload {
                    try v.write(to: path, from: fd, size: size, replace: replace, modified: modified,
                                progress: throttle.report, isCancelled: { conn.isCancelled(req.id) })
                    // "Done" must mean the data is on the device, not in a cache.
                    try v.sync()
                } else {
                    try v.read(path, to: fd, progress: throttle.report, isCancelled: { conn.isCancelled(req.id) })
                }
                throttle.flush()
                return Response(id: req.id, ok: true)
            }
        default:
            return fail(.badRequest)
        }

        var result: Response?
        var started = false
        session(for: device).perform(path: devicePath, { v in started = true; result = try work(v) }) { error in
            // A transfer closes its descriptor itself, but only if it got to run.
            if !started, let fd { close(fd) }
            if let error {
                reply(Response(id: req.id, ok: false, error: Self.code(for: error, devicePath: devicePath)))
            } else if let result {
                reply(result)
            }
            conn.finished(req.id)
        }
    }

    // MARK: - Sessions

    private func session(for device: String) -> VolumeSession {
        lock.lock(); defer { lock.unlock() }
        if let s = sessions[device] { return s }
        let s = VolumeSession(device: device, disks: disks, idleClose: idleClose, mountGuard: mountGuard)
        sessions[device] = s
        return s
    }

    /// Forgets a device's session; it closes once its queued work is done. Never blocks.
    private func dropSession(_ device: String) {
        lock.lock()
        let s = sessions.removeValue(forKey: device)
        lock.unlock()
        s?.whenClosed {}
    }

    /// Closes every session on the disk (all partitions), then runs `body`. Never blocks
    /// the caller, so the connection keeps reading (for example a cancel).
    private func closeSessions(onDisk disk: String, then body: @escaping () -> Void) {
        lock.lock()
        let whole = wholeDisk(of: disk)
        let keys = sessions.keys.filter { $0 == disk || wholeDisk(of: $0) == whole }
        let closing = keys.compactMap { sessions.removeValue(forKey: $0) }
        lock.unlock()
        let group = DispatchGroup()
        for session in closing {
            group.enter()
            session.whenClosed { group.leave() }
        }
        group.notify(queue: .global(), execute: body)
    }

    static func code(for error: Error, devicePath: String) -> ErrorCode {
        guard let e = error as? VolumeError else { return .io }
        switch e {
        case .notFound: return .notFound
        case .exists: return .exists
        case .noSpace: return .noSpace
        case .notEmpty: return .notEmpty
        case .hibernated: return .hibernated
        case .unclean: return .unclean
        case .busy: return .busy
        case .deviceGone: return .deviceGone
        case .invalid: return .badRequest
        case .cancelled: return .cancelled
        case .io: return access(devicePath, F_OK) == 0 ? .io : .deviceGone
        }
    }
}

/// Per-connection bookkeeping of requests that were asked to stop.
final class Connection: @unchecked Sendable {
    let channel: Channel
    private let lock = NSLock()
    private var cancelled: Set<Int> = []
    private var all = false

    init(channel: Channel) { self.channel = channel }

    func cancel(_ id: Int) { lock.lock(); cancelled.insert(id); lock.unlock() }
    func cancelAll() { lock.lock(); all = true; lock.unlock() }
    func finished(_ id: Int) { lock.lock(); cancelled.remove(id); lock.unlock() }
    func isCancelled(_ id: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return all || cancelled.contains(id) }
}

/// Limits progress messages to about ten per second.
final class ProgressThrottle {
    private let send: (UInt64) -> Void
    private var last = Date.distantPast
    private var latest: UInt64 = 0
    private var sent: UInt64 = .max

    init(_ send: @escaping (UInt64) -> Void) { self.send = send }

    func report(_ bytes: UInt64) {
        latest = bytes
        if Date().timeIntervalSince(last) >= 0.1 { flush() }
    }

    func flush() {
        guard sent != latest else { return }
        sent = latest
        last = Date()
        send(latest)
    }
}
