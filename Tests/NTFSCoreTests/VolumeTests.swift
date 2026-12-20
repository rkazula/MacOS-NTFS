import CNTFSShim
import Foundation
import NTFSCore
import Testing
import TestSupport

/// A temp file holding `data`, opened for reading.
private func sourceFD(_ data: Data) throws -> (fd: Int32, url: URL) {
    let url = try TestImage.tempDir().appendingPathComponent("src.bin")
    try data.write(to: url)
    return (Darwin.open(url.path, O_RDONLY), url)
}

private func upload(_ v: Volume, _ path: String, _ data: Data, replace: Bool = false,
                    progress: (UInt64) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws {
    let src = try sourceFD(data)
    defer { Darwin.close(src.fd) }
    try v.write(to: path, from: src.fd, size: UInt64(data.count), replace: replace,
                progress: progress, isCancelled: isCancelled)
}

@Suite struct VolumeTests {
    @Test func uploadRoundTrip() throws {
        let image = try TestImage.make()
        let v = try Volume(device: image.path)
        let data = TestImage.randomData(5 << 20)
        var seen: [UInt64] = []
        try upload(v, "/Zdjęcia.bin", data, progress: { seen.append($0) })
        try v.close()
        #expect(seen.last == UInt64(data.count))
        #expect(seen == seen.sorted())
        #expect(seen.count >= 5)
        try TestImage.macOSRead(image) { mount in
            try #expect(TestImage.sha256(of: mount.appendingPathComponent("Zdjęcia.bin")) == TestImage.sha256(data))
        }
    }

    @Test func downloadRoundTrip() throws {
        let v = try Volume(device: try TestImage.make().path)
        let data = TestImage.randomData(3 << 20)
        try upload(v, "/d.bin", data)
        let out = try TestImage.tempDir().appendingPathComponent("out.bin")
        let fd = Darwin.open(out.path, O_WRONLY | O_CREAT, 0o600)
        var last: UInt64 = 0
        try v.read("/d.bin", to: fd, progress: { last = $0 }, isCancelled: { false })
        Darwin.close(fd)
        #expect(last == UInt64(data.count))
        try #expect(TestImage.sha256(of: out) == TestImage.sha256(data))
        try v.close()
    }

    @Test func listSortsFoldersFirst() throws {
        let v = try Volume(device: try TestImage.make().path)
        try upload(v, "/b.txt", Data("b".utf8))
        try upload(v, "/A.txt", Data("aa".utf8))
        try v.makeDirectory("/zzz")
        let entries = try v.list("/")
        #expect(entries.map(\.name) == ["zzz", "A.txt", "b.txt"])
        #expect(entries.map(\.isDirectory) == [true, false, false])
        #expect(entries[1].size == 2)
        #expect(abs(entries[1].modified.timeIntervalSinceNow) < 120)
        try v.close()
    }

    @Test func recursiveRemove() throws {
        let v = try Volume(device: try TestImage.make().path)
        try v.makeDirectory("/drzewo")
        for a in 0..<4 {
            try v.makeDirectory("/drzewo/a\(a)")
            for b in 0..<5 {
                try v.makeDirectory("/drzewo/a\(a)/b\(b)")
                for f in 0..<10 { try upload(v, "/drzewo/a\(a)/b\(b)/f\(f).txt", Data("x\(f)".utf8)) }
            }
        }
        try #expect(v.list("/drzewo/a3/b4").count == 10)
        try v.remove("/drzewo")
        try #expect(v.list("/").isEmpty)
        try v.close()
    }

    @Test func noSpaceCleansPartial() throws {
        let v = try Volume(device: try TestImage.make(sizeMB: 16).path)
        // `size` understates the real length, so the preflight check cannot catch it.
        let src = try sourceFD(Data(count: 32 << 20))
        defer { Darwin.close(src.fd) }
        #expect(throws: VolumeError.noSpace) {
            try v.write(to: "/big.bin", from: src.fd, size: 1024, replace: false,
                        progress: { _ in }, isCancelled: { false })
        }
        try #expect(v.list("/").isEmpty)
        try v.close()
    }

    @Test func noSpaceIsDetectedBeforeWriting() throws {
        let v = try Volume(device: try TestImage.make(sizeMB: 16).path)
        var progressed = false
        #expect(throws: VolumeError.noSpace) {
            try upload(v, "/big.bin", Data(count: 32 << 20), progress: { _ in progressed = true })
        }
        #expect(!progressed)
        try #expect(v.list("/").isEmpty)
        try v.close()
    }

    @Test func cancelCleansPartial() throws {
        let v = try Volume(device: try TestImage.make().path)
        var calls = 0
        #expect(throws: VolumeError.cancelled) {
            try upload(v, "/c.bin", TestImage.randomData(4 << 20), isCancelled: { calls += 1; return calls > 2 })
        }
        try #expect(v.list("/").isEmpty)
        try v.close()
    }

    @Test func existsWithoutReplace() throws {
        let v = try Volume(device: try TestImage.make().path)
        try upload(v, "/a.txt", Data("stare".utf8))
        #expect(throws: VolumeError.exists) { try upload(v, "/A.TXT", Data("nowe".utf8)) }
        try upload(v, "/a.txt", Data("nowe!".utf8), replace: true)
        let entries = try v.list("/")
        #expect(entries.count == 1)
        #expect(entries[0].size == 5)
        try v.close()
    }

    @Test func renameAndInfo() throws {
        let v = try Volume(device: try TestImage.make(sizeMB: 64, label: "PEN").path)
        try upload(v, "/a.txt", Data("x".utf8))
        try v.rename("/a.txt", to: "/b.txt")
        try #expect(v.list("/").map(\.name) == ["b.txt"])
        #expect(throws: VolumeError.notFound) { try v.rename("/nie-ma", to: "/c") }
        let info = try v.info()
        #expect(info.label == "PEN")
        #expect(info.freeBytes > 0 && info.freeBytes < info.totalBytes)
        try v.close()
    }

    /// Decomposed (macOS-style) names must land on disk composed, as Windows writes them.
    @Test func namesAreStoredComposed() throws {
        let image = try TestImage.make(sizeMB: 16)
        let v = try Volume(device: image.path)
        let composed = "zażółć.txt".precomposedStringWithCanonicalMapping
        let decomposed = composed.decomposedStringWithCanonicalMapping
        try #require(Array(composed.utf16) != Array(decomposed.utf16))
        try upload(v, "/" + decomposed, Data("x".utf8))
        let name = try #require(v.list("/").first?.name)
        #expect(Array(name.utf16) == Array(composed.utf16))
        try v.close()
        // Look at the raw volume: the name must be there as composed UTF-16, as Windows writes it.
        let raw = try Data(contentsOf: image)
        #expect(raw.range(of: composed.data(using: .utf16LittleEndian)!) != nil)
        #expect(raw.range(of: decomposed.data(using: .utf16LittleEndian)!) == nil)
    }

    @Test func hibernatedVolumeIsRefused() throws {
        // A volume holding a hiberfil.sys that starts with the "hibr" signature is what
        // Windows leaves behind when hibernated or shut down with fast startup.
        let image = try TestImage.make()
        let v = try Volume(device: image.path)
        var block = Data(count: 4096)
        block.replaceSubrange(0..<4, with: Data("hibr".utf8))
        try upload(v, "/hiberfil.sys", block)
        try v.close()
        #expect(throws: VolumeError.hibernated) { _ = try Volume(device: image.path) }
        let ro = try Volume(device: image.path, readOnly: true)
        try #expect(ro.list("/").map(\.name) == ["hiberfil.sys"])
        try ro.close()
    }

    @Test func existingDecomposedNamesWork() throws {
        let image = try TestImage.make()
        let decomposed = "zażółć.txt".decomposedStringWithCanonicalMapping
        // Put decomposed names on the volume the way a foreign driver would.
        var raw: OpaquePointer?
        try #require(nm_open(image.path, 0, &raw) == NM_OK)
        try #require(nm_mkdir(raw, "/dir") == NM_OK)
        for path in ["/" + decomposed, "/dir/" + decomposed] {
            var f: OpaquePointer?
            try #require(nm_create(raw, path, &f) == NM_OK)
            _ = Data("treść".utf8).withUnsafeBytes { nm_write(f, $0.baseAddress, $0.count, 0) }
            try #require(nm_close_file(f) == NM_OK)
        }
        try #require(nm_close(raw) == NM_OK)

        let v = try Volume(device: image.path)
        let name = try #require(v.list("/").first { !$0.isDirectory }?.name)
        let out = try TestImage.tempDir().appendingPathComponent("o.txt")
        let fd = Darwin.open(out.path, O_WRONLY | O_CREAT, 0o600)
        try v.read("/" + name, to: fd, progress: { _ in }, isCancelled: { false })
        Darwin.close(fd)
        try #expect(Data(contentsOf: out) == Data("treść".utf8))
        // The composed spelling (what a Mac user would type) reaches the same file.
        try #expect(v.stat("/" + name.precomposedStringWithCanonicalMapping).size == 7)
        try v.rename("/" + name, to: "/nowa.txt")
        try v.remove("/nowa.txt")
        try v.remove("/dir")
        try #expect(v.list("/").isEmpty)
        try v.close()
    }

    @Test func replaceCancelledKeepsOriginal() throws {
        let v = try Volume(device: try TestImage.make().path)
        try upload(v, "/a.bin", Data("oryginał".utf8))
        var calls = 0
        #expect(throws: VolumeError.cancelled) {
            try upload(v, "/a.bin", TestImage.randomData(4 << 20), replace: true, isCancelled: { calls += 1; return calls > 2 })
        }
        let entries = try v.list("/")
        #expect(entries.map(\.name) == ["a.bin"])
        #expect(entries.first?.size == UInt64(Data("oryginał".utf8).count))
        try v.close()
    }

    @Test func replaceLeavesNoTemporaryFiles() throws {
        let image = try TestImage.make()
        let v = try Volume(device: image.path)
        try upload(v, "/a.bin", Data("stare".utf8))
        let fresh = TestImage.randomData(2 << 20)
        try upload(v, "/a.bin", fresh, replace: true)
        try #expect(v.list("/").map(\.name) == ["a.bin"])
        try v.close()
        try TestImage.macOSRead(image) { mount in
            try #expect(TestImage.sha256(of: mount.appendingPathComponent("a.bin")) == TestImage.sha256(fresh))
        }
    }

    @Test func replaceOverFolderIsRefused() throws {
        let v = try Volume(device: try TestImage.make().path)
        try v.makeDirectory("/Photos")
        try upload(v, "/Photos/ważne.jpg", Data("zdjęcie".utf8))
        #expect(throws: VolumeError.exists) { try upload(v, "/photos", Data("x".utf8), replace: true) }
        try #expect(v.list("/Photos").map(\.name) == ["ważne.jpg"])
        try v.close()
    }

    @Test func renameIntoOwnSubtreeIsRefused() throws {
        let v = try Volume(device: try TestImage.make().path)
        try v.makeDirectory("/a")
        try v.makeDirectory("/a/b")
        #expect(throws: VolumeError.invalid) { try v.rename("/a", to: "/a/b/c") }
        try #expect(v.list("/a").map(\.name) == ["b"])
        try v.close()
    }

    @Test func modificationTimeIsPreserved() throws {
        let image = try TestImage.make()
        let v = try Volume(device: image.path)
        let when = Date(timeIntervalSince1970: 1_500_000_000)
        let src = try sourceFD(Data("foto".utf8))
        defer { Darwin.close(src.fd) }
        try v.write(to: "/foto.jpg", from: src.fd, size: 4, replace: false, modified: when,
                    progress: { _ in }, isCancelled: { false })
        try #expect(v.list("/").first?.modified == when)
        try v.close()
        try TestImage.macOSRead(image) { mount in
            let attrs = try FileManager.default.attributesOfItem(atPath: mount.appendingPathComponent("foto.jpg").path)
            #expect(attrs[.modificationDate] as? Date == when)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NTFSM_SLOW"] == "1"))
    func largeFile() throws {
        let image = try TestImage.make(sizeMB: 6144)
        let v = try Volume(device: image.path)
        let url = try TestImage.tempDir().appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        let size: UInt64 = 4_831_838_208 // 4.5 GiB, above the FAT32 limit
        try h.truncate(atOffset: size - 4)
        try h.seekToEnd()
        try h.write(contentsOf: Data("TAIL".utf8))
        try h.close()
        let fd = Darwin.open(url.path, O_RDONLY)
        defer { Darwin.close(fd) }
        try v.write(to: "/big.bin", from: fd, size: size, replace: false, progress: { _ in }, isCancelled: { false })
        try v.close()
        try TestImage.macOSRead(image) { mount in
            let f = mount.appendingPathComponent("big.bin")
            let attrs = try FileManager.default.attributesOfItem(atPath: f.path)
            #expect((attrs[.size] as? UInt64) == size)
            let rh = try FileHandle(forReadingFrom: f)
            try rh.seek(toOffset: size - 4)
            #expect(rh.readData(ofLength: 4) == Data("TAIL".utf8))
            try rh.close()
        }
    }
}
