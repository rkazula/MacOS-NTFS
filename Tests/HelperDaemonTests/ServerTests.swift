import Foundation
import HelperDaemon
import HelperProtocol
import NTFSCore
import Testing
import TestSupport

/// Maps test device names to image files or attached devices; can be switched off.
final class TestPolicy: DevicePolicy, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: String]
    init(_ map: [String: String]) { self.map = map }
    func resolve(_ device: String) -> String? { lock.lock(); defer { lock.unlock() }; return map[device] }
    func set(_ device: String, _ path: String?) { lock.lock(); map[device] = path; lock.unlock() }
}

final class FakeDisks: DiskTool, @unchecked Sendable {
    var unmountError: VolumeError?
    private(set) var unmounted: [String] = []
    private(set) var ejected: [String] = []
    func unmount(_ device: String) throws { if let unmountError { throw unmountError }; unmounted.append(device) }
    func eject(_ wholeDisk: String) throws { ejected.append(wholeDisk) }
    func unmountDisk(_ wholeDisk: String) throws {}
    func partition(_ wholeDisk: String, scheme: PartitionScheme) throws -> String { throw VolumeError.invalid }
    func sizeBytes(_ wholeDisk: String) throws -> UInt64 { 0 }
}

struct Fixture {
    let server: Server
    let client: TestClient
    let policy: TestPolicy
    let disks = FakeDisks()
    let image: URL
    let socket = shortSocketPath()

    init(sizeMB: Int = 64, allowedUID: uid_t = getuid(), idle: Double = 2, device: String? = nil) throws {
        image = try TestImage.make(sizeMB: sizeMB)
        policy = TestPolicy(["img1": device ?? image.path])
        server = Server(socketPath: socket, allowedUID: allowedUID, policy: policy, disks: disks,
                        idleClose: idle, buildId: "test-build", mkntfsPath: TestImage.mkntfs)
        try server.start()
        client = try TestClient(socket: socket)
    }
}

@Suite struct ServerTests {
    @Test func helloReturnsBuildId() throws {
        let f = try Fixture(); defer { f.server.stop() }
        let r = try f.client.call(.hello)
        #expect(r.ok == true)
        #expect(r.buildId == "test-build")
    }

    @Test func listUploadDownloadRemove() throws {
        let f = try Fixture(); defer { f.server.stop() }
        let data = TestImage.randomData(6 << 20)
        var progress: [UInt64] = []
        let up = try f.client.upload(data, device: "img1", to: "/Zdjęcia.bin", onProgress: { progress.append($0) })
        #expect(up.ok == true)
        #expect(!progress.isEmpty)
        #expect(progress.last == UInt64(data.count))
        #expect(f.disks.unmounted == ["img1"])

        try #expect(f.client.call(.mkdir, device: "img1", path: "/Folder").ok == true)
        let listing = try f.client.call(.list, device: "img1", path: "/")
        #expect(listing.entries?.map(\.name) == ["Folder", "Zdjęcia.bin"])
        #expect(listing.entries?.last?.size == UInt64(data.count))

        let (down, got) = try f.client.download(device: "img1", "/Zdjęcia.bin")
        #expect(down.ok == true)
        #expect(got == data)

        let info = try f.client.call(.info, device: "img1")
        #expect(info.info?.label == "TEST")

        try #expect(f.client.call(.rename, device: "img1", path: "/Folder") { $0.newPath = "/Nowy" }.ok == true)
        try #expect(f.client.call(.remove, device: "img1", path: "/Zdjęcia.bin").ok == true)
        try #expect(f.client.call(.list, device: "img1", path: "/").entries?.map(\.name) == ["Nowy"])
        try #expect(f.client.call(.remove, device: "img1", path: "/nie-ma").error == .notFound)
    }

    @Test(arguments: [Op.info, .list, .mkdir, .remove, .upload, .download, .format, .eject, .rename])
    func policyDenies(_ op: Op) throws {
        let f = try Fixture(); defer { f.server.stop() }
        let fd = open("/dev/null", O_RDWR)
        defer { close(fd) }
        let r = try f.client.call(op, device: "disk0s1", path: "/x", fd: [.upload, .download].contains(op) ? fd : nil) {
            $0.newPath = "/y"; $0.size = 1; $0.label = "X"
        }
        #expect(r.ok == false)
        #expect(r.error == .notAllowed)
    }

    @Test func policyCheckedEveryRequest() throws {
        let f = try Fixture(); defer { f.server.stop() }
        try #expect(f.client.upload(Data("a".utf8), device: "img1", to: "/a.txt").ok == true)
        f.policy.set("img1", nil)
        try #expect(f.client.call(.list, device: "img1", path: "/").error == .notAllowed)
        // The session must have been closed: the file is on the image without waiting for idle.
        try TestImage.macOSRead(f.image) { mount in
            #expect(FileManager.default.fileExists(atPath: mount.appendingPathComponent("a.txt").path))
        }
    }

    @Test func deviceGoneMidOperation() throws {
        let image = try TestImage.make(sizeMB: 512)
        let dev = try TestImage.attachRaw(image)
        var detached = false
        // Detach at most once: afterwards the number may belong to someone else's disk.
        defer { if !detached { TestImage.detach(dev) } }
        let f = try Fixture(device: "/dev/\(dev)"); defer { f.server.stop() }
        let url = try TestImage.tempDir().appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 400 << 20)
        try h.close()
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        let started = Date()
        let r = try f.client.call(.upload, device: "img1", path: "/big.bin", fd: fd, onProgress: { _ in
            if !detached { detached = true; TestImage.yank(dev) }
        }) { $0.size = 400 << 20 }
        #expect(detached)
        #expect(r.ok == false)
        #expect(r.error == .deviceGone || r.error == .io)
        #expect(Date().timeIntervalSince(started) < 10)
        // The device number may be handed to an unrelated disk straight away, so the
        // test must not touch it again; the helper itself has to stay responsive.
        f.policy.set("img1", nil)
        try #expect(f.client.call(.hello).ok == true)
        try #expect(f.client.call(.list, device: "img1", path: "/").error == .notAllowed)
    }

    @Test func rejectsOtherUID() throws {
        let f = try Fixture(allowedUID: getuid() + 1); defer { f.server.stop() }
        #expect(throws: ChannelError.closed) { try f.client.call(.hello) }
    }

    @Test(arguments: ["/a:b", "/con", "/ok/zły?.txt", "/kropka."])
    func invalidNameRejected(_ path: String) throws {
        let f = try Fixture(); defer { f.server.stop() }
        try #expect(f.client.call(.mkdir, device: "img1", path: path).error == .invalidName)
        try #expect(f.client.upload(Data("x".utf8), device: "img1", to: path).error == .invalidName)
        try #expect(f.client.call(.rename, device: "img1", path: "/a") { $0.newPath = path }.error == .invalidName)
    }

    @Test func idleCloseFlushes() throws {
        let f = try Fixture(idle: 0.5); defer { f.server.stop() }
        let data = TestImage.randomData(1 << 20)
        try #expect(f.client.upload(data, device: "img1", to: "/idle.bin").ok == true)
        Thread.sleep(forTimeInterval: 1.5)
        try TestImage.macOSRead(f.image) { mount in
            try #expect(TestImage.sha256(of: mount.appendingPathComponent("idle.bin")) == TestImage.sha256(data))
        }
        // The session reopens transparently afterwards.
        try #expect(f.client.call(.list, device: "img1", path: "/").entries?.count == 1)
    }

    @Test func cancelUpload() throws {
        let f = try Fixture(sizeMB: 512); defer { f.server.stop() }
        let url = try TestImage.tempDir().appendingPathComponent("big.bin")
        try TestImage.randomData(1).write(to: url)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 300 << 20)
        try h.close()
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        var req = Request(id: 500, op: .upload, device: "img1", path: "/big.bin")
        req.size = 300 << 20
        try f.client.channel.send(req, passing: fd)
        var cancelSent = false
        let r = try f.client.waitFor(500, onProgress: { _ in
            if !cancelSent {
                cancelSent = true
                var c = Request(id: 501, op: .cancel); c.targetId = 500
                try? f.client.channel.send(c)
            }
        })
        #expect(cancelSent)
        #expect(r.error == .cancelled)
        try #expect(f.client.call(.list, device: "img1", path: "/").entries == [])
    }

    @Test func busyUnmount() throws {
        let f = try Fixture(); defer { f.server.stop() }
        f.disks.unmountError = .busy
        try #expect(f.client.call(.list, device: "img1", path: "/").error == .busy)
        f.disks.unmountError = nil
        try #expect(f.client.call(.list, device: "img1", path: "/").ok == true)
    }

    @Test func ejectClosesAndEjects() throws {
        let f = try Fixture(); defer { f.server.stop() }
        try #expect(f.client.upload(Data("a".utf8), device: "img1", to: "/a.txt").ok == true)
        try #expect(f.client.call(.eject, device: "img1").ok == true)
        #expect(f.disks.ejected == ["img1"])
        try TestImage.macOSRead(f.image) { mount in
            #expect(FileManager.default.fileExists(atPath: mount.appendingPathComponent("a.txt").path))
        }
    }

    @Test func badRequests() throws {
        let f = try Fixture(); defer { f.server.stop() }
        try #expect(f.client.call(.list, device: "img1").error == .badRequest)          // no path
        try #expect(f.client.call(.upload, device: "img1", path: "/a").error == .badRequest) // no descriptor
        try #expect(f.client.call(.remove, device: "img1", path: "/").error == .badRequest)
        try #expect(f.client.call(.list).error == .badRequest)                           // no device
        try #expect(f.client.call(.hello).ok == true)
    }

    /// A descriptor sent with a request that does not use one must not pile up in the root daemon.
    @Test func unusedDescriptorIsClosed() throws {
        let f = try Fixture(); defer { f.server.stop() }
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer { close(ends[0]) }
        try #expect(f.client.call(.list, device: "img1", path: "/", fd: ends[1]).ok == true)
        try #expect(f.client.call(.hello, fd: ends[1]).ok == true)
        close(ends[1])
        // Once every copy of the write end is closed, the read end reports end-of-file.
        var p = pollfd(fd: ends[0], events: Int16(POLLIN), revents: 0)
        #expect(poll(&p, 1, 3000) == 1)
        #expect(p.revents & Int16(POLLHUP) != 0)
    }

    /// A finished upload must already be on the device, not waiting for the idle close.
    @Test func replyMeansDataIsOnDisk() throws {
        let f = try Fixture(idle: 600); defer { f.server.stop() }
        let data = TestImage.randomData(3 << 20)
        try #expect(f.client.call(.mkdir, device: "img1", path: "/Dok").ok == true)
        try #expect(f.client.upload(data, device: "img1", to: "/Dok/plik.bin").ok == true)
        let copy = try TestImage.tempDir().appendingPathComponent("copy.img")
        try FileManager.default.copyItem(at: f.image, to: copy)
        try TestImage.macOSRead(copy) { mount in
            try #expect(TestImage.sha256(of: mount.appendingPathComponent("Dok/plik.bin")) == TestImage.sha256(data))
        }
    }

    @Test func renameIntoOwnSubtreeIsRejected() throws {
        let f = try Fixture(); defer { f.server.stop() }
        try #expect(f.client.call(.mkdir, device: "img1", path: "/a").ok == true)
        try #expect(f.client.call(.rename, device: "img1", path: "/a") { $0.newPath = "/a/b" }.error == .badRequest)
        try #expect(f.client.call(.remove, device: "img1", path: "/$MFT").error == .notFound)
    }

    @Test func formatNeedsAWholeDisk() throws {
        let f = try Fixture(); defer { f.server.stop() }
        f.policy.set("disk99s1", f.image.path)
        let r = try f.client.call(.format, device: "disk99s1") { $0.label = "X" }
        #expect(r.error == .badRequest)
        #expect(r.message == "format needs a whole disk")
    }

    @Test func uploadCarriesModificationTime() throws {
        let f = try Fixture(); defer { f.server.stop() }
        let url = try TestImage.tempDir().appendingPathComponent("up.bin")
        try Data("x".utf8).write(to: url)
        let fd = open(url.path, O_RDONLY); defer { close(fd) }
        try #expect(f.client.call(.upload, device: "img1", path: "/stare.txt", fd: fd) { $0.size = 1; $0.modified = 1_400_000_000 }.ok == true)
        try #expect(f.client.call(.list, device: "img1", path: "/").entries?.first?.modified == 1_400_000_000)
    }

    /// Closing a busy session must not stall the connection: other replies (and cancels) keep flowing.
    @Test func denialDoesNotBlockConnection() throws {
        let f = try Fixture(sizeMB: 1024); defer { f.server.stop() }
        let url = try TestImage.tempDir().appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 700 << 20)
        try h.close()
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        var up = Request(id: 1, op: .upload, device: "img1", path: "/big.bin")
        up.size = 700 << 20
        try f.client.channel.send(up, passing: fd)
        _ = try f.client.channel.receive(Response.self) // first progress: the upload is running
        f.policy.set("img1", nil)
        try f.client.channel.send(Request(id: 2, op: .list, device: "img1", path: "/"))
        try f.client.channel.send(Request(id: 3, op: .hello))
        var order: [Int] = []
        while order.count < 3 {
            let (r, _) = try f.client.channel.receive(Response.self)
            if r.ok != nil { order.append(r.id) }
        }
        #expect(order.firstIndex(of: 3)! < order.firstIndex(of: 1)!)
    }

    /// Ejecting a disk must close the sessions of all its partitions, not only the one named.
    @Test func ejectClosesSiblingPartitions() throws {
        let f = try Fixture(idle: 600); defer { f.server.stop() }
        let other = try TestImage.make()
        f.policy.set("disk90s1", f.image.path)
        f.policy.set("disk90s2", other.path)
        try #expect(f.client.call(.list, device: "disk90s1", path: "/").ok == true)
        try #expect(f.client.call(.eject, device: "disk90s2").ok == true)
        try #expect(f.client.call(.list, device: "disk90s1", path: "/").ok == true)
        // Reopened after the eject, so the volume was unmounted from macOS a second time.
        #expect(f.disks.unmounted.filter { $0 == "disk90s1" }.count == 2)
    }

    /// A stick pulled out and plugged back in while its session was idle works on the first try.
    @Test func replugWithinIdleWindowWorks() throws {
        let image = try TestImage.make(sizeMB: 64)
        let first = try TestImage.attachRaw(image)
        let f = try Fixture(idle: 600, device: "/dev/\(first)"); defer { f.server.stop() }
        try #expect(f.client.upload(Data("a".utf8), device: "img1", to: "/a.txt").ok == true)
        TestImage.yank(first)
        let second = try TestImage.attachRaw(image)
        defer { TestImage.detach(second) }
        f.policy.set("img1", "/dev/\(second)")
        let r = try f.client.call(.list, device: "img1", path: "/")
        #expect(r.ok == true, "first request after re-plug failed: \(String(describing: r.error)) (disk \(first) -> \(second))")
        #expect(r.entries?.map(\.name) == ["a.txt"])
    }

    @Test func uncleanVolumeIsRepairedOnlyOnRequest() throws {
        let f = try Fixture(); defer { f.server.stop() }
        try TestImage.makeJournalUnclean(f.image)
        try #expect(f.client.call(.list, device: "img1", path: "/").error == .unclean)
        try #expect(f.client.call(.repair, device: "img1").ok == true)
        try #expect(f.client.upload(Data("ok".utf8), device: "img1", to: "/po.txt").ok == true)
        try #expect(f.client.call(.list, device: "img1", path: "/").entries?.map(\.name) == ["po.txt"])
    }

    /// While the helper has a volume open, macOS must not mount it behind its back.
    @Test func macOSCannotMountWhileOpen() throws {
        let image = try TestImage.make(sizeMB: 64)
        let disk = try TestImage.attachRaw(image)
        defer { TestImage.detach(disk) }
        let f = try Fixture(idle: 600, device: "/dev/\(disk)")
        try #expect(f.client.call(.list, device: "img1", path: "/").ok == true)
        #expect(throws: (any Error).self) { try TestImage.run("/usr/sbin/diskutil", ["mount", disk]) }
        f.server.stop()
        // Released once the helper lets go.
        _ = try TestImage.run("/usr/sbin/diskutil", ["mount", "readOnly", disk])
        _ = try? TestImage.run("/usr/sbin/diskutil", ["unmount", disk])
    }

    @Test func disconnectStopsRunningUpload() throws {
        let f = try Fixture(sizeMB: 512); defer { f.server.stop() }
        let url = try TestImage.tempDir().appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 300 << 20)
        try h.close()
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        var req = Request(id: 1, op: .upload, device: "img1", path: "/big.bin")
        req.size = 300 << 20
        try f.client.channel.send(req, passing: fd)
        _ = try f.client.channel.receive(Response.self) // first progress
        f.client.channel.close()
        let second = try TestClient(socket: f.socket)
        let listing = try second.call(.list, device: "img1", path: "/")
        #expect(listing.entries == [])
    }
}
