import Foundation
import HelperDaemon
import HelperProtocol
import NTFSCore
import Testing
import TestSupport

@Suite(.serialized) struct FormatterTests {
    @Test func schemeBoundary() {
        #expect(scheme(forDiskBytes: 32_000_000_000) == .mbr)
        #expect(scheme(forDiskBytes: 2_199_023_255_552) == .mbr)
        #expect(scheme(forDiskBytes: 2_199_023_255_553) == .gpt)
    }

    private func check(scheme: PartitionScheme, label: String) throws {
        let image = try TestImage.blank(sizeMB: 256)
        let disk = try TestImage.attachRaw(image)
        defer { TestImage.detach(disk) }
        let formatter = Formatter(disks: DiskUtil(), mkntfsPath: TestImage.mkntfs, forcedScheme: scheme)
        let part = try formatter.format(wholeDisk: disk, devicePath: "/dev/\(disk)", label: label)
        #expect(part.hasPrefix(disk + "s"))

        let info = try TestImage.run("/usr/sbin/diskutil", ["info", part])
        #expect(info.contains("Windows_NTFS") || info.contains("Microsoft Basic Data"))

        _ = try? TestImage.run("/usr/sbin/diskutil", ["unmount", part])
        let v = try Volume(device: "/dev/\(part)")
        try #expect(v.info().label == label)
        try #expect(v.list("/").isEmpty)
        try #expect(v.info().totalBytes > 200 << 20)
        try v.close()
    }

    @Test func formatsAttachedImageWithMBR() throws { try check(scheme: .mbr, label: "PENDRIVE") }
    @Test func formatsAttachedImageWithGPT() throws { try check(scheme: .gpt, label: "Duży dysk") }

    @Test func formatThroughServer() throws {
        let image = try TestImage.blank(sizeMB: 256)
        let disk = try TestImage.attachRaw(image)
        defer { TestImage.detach(disk) }
        let socket = shortSocketPath()
        let policy = TestPolicy([disk: "/dev/\(disk)"])
        let server = Server(socketPath: socket, allowedUID: getuid(), policy: policy, disks: DiskUtil(),
                            buildId: "t", mkntfsPath: TestImage.mkntfs)
        try server.start(); defer { server.stop() }
        let client = try TestClient(socket: socket)

        try #expect(client.call(.format, device: disk) { $0.label = String(repeating: "a", count: 33) }.error == .badRequest)
        try #expect(client.call(.format, device: disk) { $0.label = "a:b" }.error == .badRequest)
        try #expect(client.call(.format, device: disk).error == .badRequest)
        try #expect(client.call(.format, device: "disk0") { $0.label = "X" }.error == .notAllowed)

        let r = try client.call(.format, device: disk) { $0.label = "NOWY" }
        #expect(r.ok == true)
        let part = try #require(r.device)
        policy.set(part, "/dev/\(part)")
        try #expect(client.upload(Data("witaj".utf8), device: part, to: "/a.txt").ok == true)
        try #expect(client.call(.info, device: part).info?.label == "NOWY")
    }

    @Test func mkntfsFailureIsReported() throws {
        let image = try TestImage.blank(sizeMB: 256)
        let disk = try TestImage.attachRaw(image)
        defer { TestImage.detach(disk) }
        let formatter = Formatter(disks: DiskUtil(), mkntfsPath: "/usr/bin/false")
        #expect(throws: VolumeError.io) {
            _ = try formatter.format(wholeDisk: disk, devicePath: "/dev/\(disk)", label: "X")
        }
    }
}
