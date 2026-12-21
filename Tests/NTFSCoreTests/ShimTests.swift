import CNTFSShim
import Foundation
import Testing
import TestSupport

private func open(_ image: URL) throws -> OpaquePointer {
    var v: OpaquePointer?
    let rc = nm_open(image.path, 0, &v)
    try #require(rc == NM_OK, "nm_open rc=\(rc)")
    return v!
}

private func writeFile(_ v: OpaquePointer, _ path: String, _ data: Data) -> Int32 {
    var f: OpaquePointer?
    let rc = nm_create(v, path, &f)
    if rc != NM_OK { return rc }
    let n = data.withUnsafeBytes { nm_write(f, $0.baseAddress, data.count, 0) }
    let closeRC = nm_close_file(f)
    if n < 0 { return Int32(-n) }
    return n == Int64(data.count) ? closeRC : NM_EIO
}

private struct Listed: Equatable { var name: String; var isDir: Bool; var size: UInt64 }

private func list(_ v: OpaquePointer, _ path: String) -> (Int32, [Listed]) {
    final class Box { var items: [Listed] = [] }
    let box = Box()
    let rc = nm_list(v, path, { e, ctx in
        let box = Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue()
        box.items.append(Listed(name: String(cString: e!.pointee.name), isDir: e!.pointee.is_dir != 0,
                                size: e!.pointee.size))
        return 0
    }, Unmanaged.passUnretained(box).toOpaque())
    return (rc, box.items)
}

@Suite struct ShimTests {
    @Test func openFreshVolume() throws {
        let v = try open(try TestImage.make(sizeMB: 64, label: "TEST"))
        var info = nm_volinfo()
        #expect(nm_info(v, &info) == NM_OK)
        let label = withUnsafeBytes(of: info.label) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        #expect(label == "TEST")
        #expect(info.free_bytes < info.total_bytes)
        #expect(info.total_bytes > 60 << 20)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func createWriteReadBack() throws {
        let image = try TestImage.make()
        let v = try open(image)
        let data = TestImage.randomData(1 << 20)
        #expect(writeFile(v, "/zażółć gęślą jaźń.txt", data) == NM_OK)
        #expect(nm_close(v) == NM_OK)
        try TestImage.macOSRead(image) { mount in
            let seen = try Data(contentsOf: mount.appendingPathComponent("zażółć gęślą jaźń.txt"))
            #expect(TestImage.sha256(seen) == TestImage.sha256(data))
        }
    }

    @Test func readReturnsWrittenBytes() throws {
        let v = try open(try TestImage.make())
        let data = TestImage.randomData(300_000)
        #expect(writeFile(v, "/r.bin", data) == NM_OK)
        var f: OpaquePointer?
        #expect(nm_open_file(v, "/r.bin", &f) == NM_OK)
        var back = Data(count: 300_000)
        let n = back.withUnsafeMutableBytes { nm_read(f, $0.baseAddress, 300_000, 0) }
        #expect(n == 300_000)
        #expect(back == data)
        #expect(nm_close_file(f) == NM_OK)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func listShowsEntries() throws {
        let v = try open(try TestImage.make())
        #expect(nm_mkdir(v, "/A") == NM_OK)
        #expect(writeFile(v, "/A/b.bin", TestImage.randomData(12345)) == NM_OK)
        let (rc, inA) = list(v, "/A")
        #expect(rc == NM_OK)
        #expect(inA == [Listed(name: "b.bin", isDir: false, size: 12345)])
        let (_, inRoot) = list(v, "/")
        #expect(inRoot == [Listed(name: "A", isDir: true, size: 0)])
        var st = nm_entry()
        #expect(nm_stat(v, "/A/b.bin", &st) == NM_OK)
        #expect(st.size == 12345)
        #expect(abs(Double(st.mtime_unix) - Date().timeIntervalSince1970) < 120)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func removeAndRename() throws {
        let v = try open(try TestImage.make())
        #expect(nm_mkdir(v, "/D") == NM_OK)
        #expect(writeFile(v, "/D/a.txt", Data("x".utf8)) == NM_OK)
        #expect(nm_remove(v, "/D") == NM_ENOTEMPTY)
        #expect(nm_rename(v, "/D/a.txt", "/moved.txt") == NM_OK)
        #expect(list(v, "/D").1.isEmpty)
        #expect(list(v, "/").1.map(\.name).sorted() == ["D", "moved.txt"])
        #expect(nm_remove(v, "/D") == NM_OK)
        #expect(nm_remove(v, "/moved.txt") == NM_OK)
        #expect(nm_remove(v, "/moved.txt") == NM_ENOENT)
        #expect(list(v, "/").1.isEmpty)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func caseInsensitiveCollision() throws {
        let v = try open(try TestImage.make())
        #expect(writeFile(v, "/Raport.pdf", Data("a".utf8)) == NM_OK)
        var f: OpaquePointer?
        #expect(nm_create(v, "/raport.pdf", &f) == NM_EEXIST)
        #expect(nm_mkdir(v, "/RAPORT.PDF") == NM_EEXIST)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func outOfSpace() throws {
        let v = try open(try TestImage.make(sizeMB: 16))
        #expect(writeFile(v, "/big.bin", Data(count: 32 << 20)) == NM_ENOSPC)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func missingDeviceIsReported() {
        var v: OpaquePointer?
        #expect(nm_open("/nonexistent/disk.img", 0, &v) == NM_EDEVICE)
    }

    @Test func notNTFSIsRejected() throws {
        var v: OpaquePointer?
        #expect(nm_open(try TestImage.blank(sizeMB: 8).path, 0, &v) == NM_EINVAL)
    }

    /// Sticks written by other macOS drivers can hold decomposed names; they must stay usable.
    @Test func decomposedNameStaysReachable() throws {
        let v = try open(try TestImage.make())
        let decomposed = "zażółć.txt".decomposedStringWithCanonicalMapping
        #expect(writeFile(v, "/" + decomposed, Data("abc".utf8)) == NM_OK)
        let listed = try #require(list(v, "/").1.first?.name)
        #expect(Array(listed.utf16) == Array(decomposed.utf16))
        var f: OpaquePointer?
        #expect(nm_open_file(v, "/" + listed, &f) == NM_OK)
        #expect(nm_close_file(f) == NM_OK)
        #expect(nm_remove(v, "/" + listed) == NM_OK)
        #expect(list(v, "/").1.isEmpty)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func systemFilesAreOffLimits() throws {
        let image = try TestImage.make()
        let v = try open(image)
        var f: OpaquePointer?
        #expect(nm_remove(v, "/$MFT") == NM_ENOENT)
        #expect(nm_remove(v, "/$Bitmap") == NM_ENOENT)
        #expect(nm_rename(v, "/$Boot", "/boot.bin") == NM_ENOENT)
        #expect(nm_open_file(v, "/$MFT", &f) == NM_ENOENT)
        #expect(nm_create(v, "/$Extend/x.txt", &f) == NM_ENOENT)
        var st = nm_entry()
        #expect(nm_stat(v, "/$MFT", &st) == NM_ENOENT)
        #expect(nm_stat(v, "/", &st) == NM_OK)
        #expect(writeFile(v, "/ok.txt", Data("x".utf8)) == NM_OK)
        #expect(nm_close(v) == NM_OK)
        try TestImage.macOSRead(image) { mount in
            #expect(FileManager.default.fileExists(atPath: mount.appendingPathComponent("ok.txt").path))
        }
    }

    @Test func renameIntoOwnSubtreeIsRefused() throws {
        let v = try open(try TestImage.make())
        #expect(nm_mkdir(v, "/a") == NM_OK)
        #expect(nm_mkdir(v, "/a/b") == NM_OK)
        #expect(nm_rename(v, "/a", "/a/b/c") == NM_EINVAL)
        #expect(nm_rename(v, "/a", "/A/b/c") == NM_EINVAL)
        #expect(nm_rename(v, "/a", "/a") == NM_EINVAL)
        #expect(list(v, "/").1.map(\.name) == ["a"])
        #expect(list(v, "/a").1.map(\.name) == ["b"])
        #expect(nm_close(v) == NM_OK)
    }

    @Test func modificationTimeCanBeSet() throws {
        let v = try open(try TestImage.make())
        var f: OpaquePointer?
        #expect(nm_create(v, "/old.txt", &f) == NM_OK)
        nm_set_mtime(f, 1_000_000_000)
        #expect(nm_close_file(f) == NM_OK)
        var st = nm_entry()
        #expect(nm_stat(v, "/old.txt", &st) == NM_OK)
        #expect(st.mtime_unix == 1_000_000_000)
        #expect(nm_sync(v) == NM_OK)
        #expect(nm_close(v) == NM_OK)
    }

    /// A journal Windows left open must not be thrown away silently: plain opening is refused,
    /// reading still works, and only an explicit recovery opens it for writing.
    @Test func uncleanJournalNeedsExplicitRecovery() throws {
        let image = try TestImage.make()
        try TestImage.makeJournalUnclean(image)
        var v: OpaquePointer?
        #expect(nm_open(image.path, 0, &v) == NM_EUNCLEAN)
        #expect(nm_open(image.path, NM_OPEN_READONLY, &v) == NM_OK)
        #expect(nm_close(v) == NM_OK)
        #expect(nm_open(image.path, NM_OPEN_RECOVER, &v) == NM_OK)
        #expect(nm_close(v) == NM_OK)
        #expect(nm_open(image.path, 0, &v) == NM_OK)
        #expect(nm_close(v) == NM_OK)
    }

    @Test func failedCreateLeavesNoEmptyFile() throws {
        let v = try open(try TestImage.make())
        var f: OpaquePointer?
        nm_test_fail_next_attr_open = 1
        #expect(nm_create(v, "/x.txt", &f) == NM_EIO)
        #expect(f == nil)
        #expect(list(v, "/").1.isEmpty)
        #expect(nm_close(v) == NM_OK)
    }
}
