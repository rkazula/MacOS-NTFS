import Foundation
import HelperProtocol

public enum HelperState: Equatable, Sendable { case ready, notInstalled, versionMismatch }

public enum HelperError: Error, Equatable, Sendable {
    /// The helper answered with an error.
    case code(ErrorCode)
    /// The helper is not running or the connection broke.
    case unavailable
    /// A file on the Mac could not be opened or created.
    case localFile
}

/// Talks to the privileged helper. Safe to use from any task; reconnects when needed.
public final class HelperClient: @unchecked Sendable {
    private let socketPath: String
    private let expectedBuildId: String
    private let lock = NSLock()
    private var channel: Channel?
    private var nextId = 1
    private var pending: [Int: Waiter] = [:]

    private struct Waiter {
        let progress: (@Sendable (UInt64) -> Void)?
        let continuation: CheckedContinuation<Response, Error>
    }

    public init(socketPath: String = helperSocketPath, expectedBuildId: String) {
        self.socketPath = socketPath
        self.expectedBuildId = expectedBuildId
    }

    // MARK: - API

    public func state() async -> HelperState {
        let hello = Task { try await self.request(Request(id: 0, op: .hello)) }
        let timeout = Task { try await Task.sleep(for: .seconds(1.5)); hello.cancel(); self.disconnect() }
        defer { timeout.cancel() }
        guard let response = try? await hello.value else { return .notInstalled }
        return response.buildId == expectedBuildId ? .ready : .versionMismatch
    }

    public func info(_ device: String) async throws -> VolumeInfoDTO {
        guard let info = try await request(Request(id: 0, op: .info, device: device)).info else {
            throw HelperError.unavailable
        }
        return info
    }

    public func list(_ device: String, _ path: String) async throws -> [EntryDTO] {
        try await request(Request(id: 0, op: .list, device: device, path: path)).entries ?? []
    }

    public func makeDirectory(_ device: String, _ path: String) async throws {
        try await request(Request(id: 0, op: .mkdir, device: device, path: path))
    }

    public func rename(_ device: String, _ from: String, to: String) async throws {
        var req = Request(id: 0, op: .rename, device: device, path: from)
        req.newPath = to
        try await request(req)
    }

    public func remove(_ device: String, _ path: String) async throws {
        try await request(Request(id: 0, op: .remove, device: device, path: path))
    }

    /// Copies a file from the Mac onto the volume. Cancel the calling task to stop it.
    public func upload(_ device: String, local: URL, to path: String, replace: Bool,
                       progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let fd = open(local.path, O_RDONLY)
        guard fd >= 0 else { throw HelperError.localFile }
        defer { close(fd) }
        var st = stat()
        fstat(fd, &st)
        var req = Request(id: 0, op: .upload, device: device, path: path)
        req.size = UInt64(max(0, st.st_size))
        req.replace = replace
        req.modified = Double(st.st_mtimespec.tv_sec)
        try await request(req, passing: fd, progress: progress)
    }

    /// Copies a file from the volume to a new file on the Mac; a failed copy leaves nothing behind.
    public func download(_ device: String, _ path: String, to local: URL,
                         progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let fd = open(local.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw HelperError.localFile }
        defer { close(fd) }
        do {
            try await request(Request(id: 0, op: .download, device: device, path: path), passing: fd, progress: progress)
        } catch {
            unlink(local.path)
            throw error
        }
    }

    /// Erases the whole disk; returns the new NTFS partition (e.g. "disk4s1").
    public func format(wholeDisk: String, label: String) async throws -> String {
        var req = Request(id: 0, op: .format, device: wholeDisk)
        req.label = label
        guard let device = try await request(req).device else { throw HelperError.unavailable }
        return device
    }

    /// Opens a volume Windows did not close properly, discarding its unfinished changes.
    public func repair(_ device: String) async throws {
        try await request(Request(id: 0, op: .repair, device: device))
    }

    public func eject(_ device: String) async throws {
        try await request(Request(id: 0, op: .eject, device: device))
    }

    // MARK: - Transport

    @discardableResult
    private func request(_ template: Request, passing fd: Int32? = nil,
                         progress: (@Sendable (UInt64) -> Void)? = nil) async throws -> Response {
        // A task cancelled before anything was sent must not start work in the helper.
        if Task.isCancelled { throw HelperError.code(.cancelled) }
        var req = template
        req.id = allocateId()
        let id = req.id
        let response: Response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Response, Error>) in
                do {
                    let channel = try self.connected()
                    self.lock.lock()
                    self.pending[id] = Waiter(progress: progress, continuation: cont)
                    self.lock.unlock()
                    do { try channel.send(req, passing: fd) } catch {
                        self.lock.lock()
                        let waiter = self.pending.removeValue(forKey: id)
                        self.lock.unlock()
                        self.disconnect()
                        waiter?.continuation.resume(throwing: HelperError.unavailable)
                    }
                } catch {
                    cont.resume(throwing: HelperError.unavailable)
                }
            }
        } onCancel: {
            self.lock.lock()
            let channel = self.channel
            let cancelId = self.nextId
            self.nextId += 1
            self.lock.unlock()
            var cancel = Request(id: cancelId, op: .cancel)
            cancel.targetId = id
            try? channel?.send(cancel)
        }
        if response.ok == true { return response }
        throw HelperError.code(response.error ?? .io)
    }

    private func allocateId() -> Int {
        lock.lock(); defer { lock.unlock() }
        nextId += 1
        return nextId - 1
    }

    private func connected() throws -> Channel {
        lock.lock(); defer { lock.unlock() }
        if let channel { return channel }
        let ch = Channel(fd: try connectUnix(path: socketPath))
        channel = ch
        Thread.detachNewThread { [weak self] in self?.readLoop(ch) }
        return ch
    }

    private func readLoop(_ ch: Channel) {
        while let (response, fd) = try? ch.receive(Response.self) {
            if let fd { close(fd) }
            lock.lock()
            if response.ok == nil {
                let progress = pending[response.id]?.progress
                lock.unlock()
                progress?(response.progressBytes ?? 0)
            } else {
                let waiter = pending.removeValue(forKey: response.id)
                lock.unlock()
                waiter?.continuation.resume(returning: response)
            }
        }
        drop(ch)
    }

    /// Forgets the connection and fails everything that was waiting on it.
    private func drop(_ ch: Channel) {
        lock.lock()
        guard channel === ch else { lock.unlock(); return }
        channel = nil
        let waiting = pending
        pending = [:]
        lock.unlock()
        ch.close()
        waiting.values.forEach { $0.continuation.resume(throwing: HelperError.unavailable) }
    }

    private func disconnect() {
        lock.lock()
        let ch = channel
        lock.unlock()
        if let ch { drop(ch) }
    }
}
