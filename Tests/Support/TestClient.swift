import Foundation
import HelperProtocol

/// A blocking protocol client for tests.
public final class TestClient {
    public let channel: Channel
    private var nextId = 1

    public init(socket: String) throws {
        channel = Channel(fd: try connectUnix(path: socket))
    }

    public func newId() -> Int { defer { nextId += 1 }; return nextId }

    /// Sends a request and waits for its final reply; progress updates are collected.
    @discardableResult
    public func call(_ op: Op, device: String? = nil, path: String? = nil, fd: Int32? = nil,
                     onProgress: ((UInt64) -> Void)? = nil,
                     _ configure: (inout Request) -> Void = { _ in }) throws -> Response {
        var req = Request(id: newId(), op: op, device: device, path: path)
        configure(&req)
        try channel.send(req, passing: fd)
        return try waitFor(req.id, onProgress: onProgress)
    }

    public func waitFor(_ id: Int, onProgress: ((UInt64) -> Void)? = nil) throws -> Response {
        while true {
            let (resp, _) = try channel.receive(Response.self)
            guard resp.id == id else { continue }
            if resp.ok == nil { onProgress?(resp.progressBytes ?? 0); continue }
            return resp
        }
    }

    public func upload(_ data: Data, device: String, to path: String, replace: Bool = false,
                       onProgress: ((UInt64) -> Void)? = nil) throws -> Response {
        let url = try TestImage.tempDir().appendingPathComponent("up.bin")
        try data.write(to: url)
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        return try call(.upload, device: device, path: path, fd: fd, onProgress: onProgress) {
            $0.size = UInt64(data.count); $0.replace = replace
        }
    }

    public func download(device: String, _ path: String) throws -> (Response, Data) {
        let url = try TestImage.tempDir().appendingPathComponent("down.bin")
        let fd = open(url.path, O_WRONLY | O_CREAT, 0o600)
        defer { close(fd) }
        let resp = try call(.download, device: device, path: path, fd: fd)
        return (resp, (try? Data(contentsOf: url)) ?? Data())
    }
}

public func shortSocketPath() -> String {
    "/tmp/nm-\(getpid())-\(UInt32.random(in: 0...999_999)).sock"
}
