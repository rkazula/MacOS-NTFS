import Foundation

public enum ChannelError: Error, Equatable, Sendable {
    case closed, io(Int32), malformed, pathTooLong
}

/// Newline-delimited JSON over a Unix socket, with optional file descriptor passing.
/// A line that travels with a descriptor is prefixed with "@".
/// `send` may be called from several threads; `receive` from one.
public final class Channel: @unchecked Sendable {
    public let fd: Int32
    private let sendLock = NSLock()
    private var buffer = Data()
    private var pendingFDs: [Int32] = []
    private var closed = false

    public init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close() }

    public func close() {
        sendLock.lock(); defer { sendLock.unlock() }
        if closed { return }
        closed = true
        Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        pendingFDs.forEach { Darwin.close($0) }
        pendingFDs = []
    }

    public var peerUID: uid_t {
        get throws {
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0 else { throw ChannelError.io(errno) }
            return uid
        }
    }

    public func send<T: Encodable>(_ message: T, passing passed: Int32? = nil) throws {
        var line = Data()
        if passed != nil { line.append(UInt8(ascii: "@")) }
        line.append(try JSONEncoder().encode(message))
        line.append(UInt8(ascii: "\n"))
        sendLock.lock(); defer { sendLock.unlock() }
        if closed { throw ChannelError.closed }
        var offset = 0
        if let passed {
            offset = try sendFirstChunk(line, with: passed)
        }
        while offset < line.count {
            let n = line.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + offset, line.count - offset, 0) }
            if n < 0 {
                if errno == EINTR { continue }
                throw errno == EPIPE ? ChannelError.closed : ChannelError.io(errno)
            }
            offset += n
        }
    }

    /// Blocks for the next message. A returned descriptor belongs to the caller.
    public func receive<T: Decodable>(_ type: T.Type) throws -> (T, Int32?) {
        while true {
            if let nl = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                var line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                var passed: Int32?
                if line.first == UInt8(ascii: "@") {
                    line.removeFirst()
                    guard !pendingFDs.isEmpty else { throw ChannelError.malformed }
                    passed = pendingFDs.removeFirst()
                }
                do {
                    return (try JSONDecoder().decode(T.self, from: line), passed)
                } catch {
                    if let passed { Darwin.close(passed) }
                    throw ChannelError.malformed
                }
            }
            if buffer.count > 16 << 20 { throw ChannelError.malformed }
            try fill()
        }
    }

    // MARK: - Low level

    private static let controlSize = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size * 4

    private func sendFirstChunk(_ line: Data, with passed: Int32) throws -> Int {
        var control = [UInt8](repeating: 0, count: Int(CMSG_SPACE_INT))
        return try line.withUnsafeBytes { raw -> Int in
            var iov = iovec(iov_base: UnsafeMutableRawPointer(mutating: raw.baseAddress!), iov_len: line.count)
            return try control.withUnsafeMutableBytes { cbuf -> Int in
                let cmsg = cbuf.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
                cmsg.pointee.cmsg_len = socklen_t(CMSG_LEN_INT)
                cmsg.pointee.cmsg_level = SOL_SOCKET
                cmsg.pointee.cmsg_type = SCM_RIGHTS
                (cbuf.baseAddress! + cmsgDataOffset).storeBytes(of: passed, as: Int32.self)
                var msg = msghdr()
                msg.msg_iov = withUnsafeMutablePointer(to: &iov) { $0 }
                msg.msg_iovlen = 1
                msg.msg_control = cbuf.baseAddress
                msg.msg_controllen = socklen_t(CMSG_SPACE_INT)
                while true {
                    let n = sendmsg(fd, &msg, 0)
                    if n >= 0 { return n }
                    if errno == EINTR { continue }
                    throw errno == EPIPE ? ChannelError.closed : ChannelError.io(errno)
                }
            }
        }
    }

    private func fill() throws {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var control = [UInt8](repeating: 0, count: 256)
        let n: Int = try chunk.withUnsafeMutableBytes { raw -> Int in
            var iov = iovec(iov_base: raw.baseAddress, iov_len: raw.count)
            return try control.withUnsafeMutableBytes { cbuf -> Int in
                var msg = msghdr()
                msg.msg_iov = withUnsafeMutablePointer(to: &iov) { $0 }
                msg.msg_iovlen = 1
                msg.msg_control = cbuf.baseAddress
                msg.msg_controllen = socklen_t(cbuf.count)
                while true {
                    let n = recvmsg(fd, &msg, 0)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw (errno == ECONNRESET || errno == EBADF) ? ChannelError.closed : ChannelError.io(errno)
                    }
                    var offset = 0
                    let total = Int(msg.msg_controllen)
                    while offset + MemoryLayout<cmsghdr>.size <= total {
                        let hdr = (cbuf.baseAddress! + offset).load(as: cmsghdr.self)
                        let len = Int(hdr.cmsg_len)
                        if len < MemoryLayout<cmsghdr>.size { break }
                        if hdr.cmsg_level == SOL_SOCKET && hdr.cmsg_type == SCM_RIGHTS {
                            var p = offset + cmsgDataOffset
                            while p + MemoryLayout<Int32>.size <= offset + len {
                                let received = (cbuf.baseAddress! + p).loadUnaligned(as: Int32.self)
                                // Descriptors nobody claims must not accumulate.
                                if pendingFDs.count < 8 { pendingFDs.append(received) } else { Darwin.close(received) }
                                p += MemoryLayout<Int32>.size
                            }
                        }
                        offset += (len + 3) & ~3
                    }
                    return n
                }
            }
        }
        if n == 0 { throw ChannelError.closed }
        buffer.append(contentsOf: chunk[0..<n])
    }
}

// Darwin's CMSG_* macros are not visible from Swift; cmsghdr is 12 bytes, 4-byte aligned.
private let cmsgDataOffset = (MemoryLayout<cmsghdr>.size + 3) & ~3
private let CMSG_LEN_INT = cmsgDataOffset + MemoryLayout<Int32>.size
private let CMSG_SPACE_INT = (CMSG_LEN_INT + 3) & ~3

private func withUnixAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R) throws -> R {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < capacity else { throw ChannelError.pathTooLong }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
    return try withUnsafePointer(to: &addr) {
        try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
}

/// Connects to a Unix socket; the caller owns the returned descriptor.
public func connectUnix(path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ChannelError.io(errno) }
    do {
        try withUnixAddress(path) { addr, len in
            if connect(fd, addr, len) != 0 { throw ChannelError.io(errno) }
        }
    } catch { close(fd); throw error }
    return fd
}

/// Creates a listening Unix socket at `path`, replacing a stale one.
public func listenUnix(path: String) throws -> Int32 {
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ChannelError.io(errno) }
    do {
        try withUnixAddress(path) { addr, len in
            if bind(fd, addr, len) != 0 { throw ChannelError.io(errno) }
        }
        if listen(fd, 8) != 0 { throw ChannelError.io(errno) }
    } catch { close(fd); throw error }
    return fd
}
