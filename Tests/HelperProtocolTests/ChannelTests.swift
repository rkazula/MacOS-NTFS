import Foundation
import HelperProtocol
import Testing
import TestSupport

private func pair() -> (Channel, Channel) {
    var fds: [Int32] = [0, 0]
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    return (Channel(fd: fds[0]), Channel(fd: fds[1]))
}

@Suite struct ChannelTests {
    @Test func requestRoundTrips() throws {
        let (a, b) = pair()
        var req = Request(id: 7, op: .rename)
        req.device = "disk4s1"; req.path = "/zażółć.txt"; req.newPath = "/b.txt"
        try a.send(req)
        let (got, fd) = try b.receive(Request.self)
        #expect(got == req)
        #expect(fd == nil)
    }

    @Test func descriptorTravelsWithMessage() throws {
        let (a, b) = pair()
        let url = try TestImage.tempDir().appendingPathComponent("f.txt")
        try Data("treść".utf8).write(to: url)
        let src = open(url.path, O_RDONLY)
        try a.send(Request(id: 1, op: .upload), passing: src)
        close(src)
        let (got, fd) = try b.receive(Request.self)
        #expect(got.op == .upload)
        let received = try #require(fd)
        #expect(FileHandle(fileDescriptor: received, closeOnDealloc: true).readDataToEndOfFile() == Data("treść".utf8))
    }

    @Test func messagesSentTogetherArriveSeparately() throws {
        let (a, b) = pair()
        let url = try TestImage.tempDir().appendingPathComponent("f.txt")
        try Data("x".utf8).write(to: url)
        let src = open(url.path, O_RDONLY)
        try a.send(Request(id: 1, op: .hello))
        try a.send(Request(id: 2, op: .download), passing: src)
        try a.send(Request(id: 3, op: .list))
        let r1 = try b.receive(Request.self), r2 = try b.receive(Request.self), r3 = try b.receive(Request.self)
        let ids: [Int] = [r1.0.id, r2.0.id, r3.0.id]
        #expect(ids == [1, 2, 3])
        #expect(r1.1 == nil)
        #expect(r2.1 != nil)
        #expect(r3.1 == nil)
    }

    @Test func peerUIDIsOurs() throws {
        let (a, _) = pair()
        let uid = try a.peerUID
        #expect(uid == getuid())
    }

    @Test func closedPeerThrows() throws {
        let (a, b) = pair()
        a.close()
        #expect(throws: ChannelError.closed) { _ = try b.receive(Request.self) }
    }

    @Test func responseCarriesListing() throws {
        let (a, b) = pair()
        var resp = Response(id: 3, ok: true)
        resp.entries = [EntryDTO(name: "a", isDirectory: true, size: 0, modified: 1_700_000_000)]
        resp.info = VolumeInfoDTO(label: "PEN", totalBytes: 10, freeBytes: 4)
        try a.send(resp)
        let got = try b.receive(Response.self).0
        #expect(got == resp)
    }

    @Test func connectAndListenOverPath() throws {
        let path = "/tmp/nm-test-\(getpid())-\(UInt32.random(in: 0...99999)).sock"
        defer { unlink(path) }
        let listener = try listenUnix(path: path)
        defer { close(listener) }
        let client = Channel(fd: try connectUnix(path: path))
        let server = Channel(fd: accept(listener, nil, nil))
        try client.send(Request(id: 9, op: .hello))
        let got = try server.receive(Request.self).0
        #expect(got.id == 9)
        #expect(throws: ChannelError.self) { _ = try connectUnix(path: path + ".missing") }
    }
}
