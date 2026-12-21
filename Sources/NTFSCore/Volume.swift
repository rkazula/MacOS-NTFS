import CNTFSShim
import Foundation

public struct Entry: Equatable, Sendable {
    public let name: String
    public let isDirectory: Bool
    public let size: UInt64
    public let modified: Date

    public init(name: String, isDirectory: Bool, size: UInt64, modified: Date) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
    }
}

public struct VolumeInfo: Equatable, Sendable {
    public let label: String
    public let totalBytes: UInt64
    public let freeBytes: UInt64
}

/// One open NTFS volume. Paths are absolute within the volume ("/Photos/a.jpg").
/// Use from one thread at a time; `close()` flushes everything to the device.
public final class Volume {
    private var handle: OpaquePointer?
    static let bufferSize = 1 << 20

    /// `recover` discards a journal Windows left open (its unfinished changes are lost);
    /// without it such a volume throws `.unclean`.
    public init(device: String, readOnly: Bool = false, recover: Bool = false) throws {
        var v: OpaquePointer?
        let flags = readOnly ? NM_OPEN_READONLY : recover ? NM_OPEN_RECOVER : 0
        let rc = nm_open(device, Int32(flags), &v)
        guard rc == NM_OK, let v else { throw VolumeError(code: rc) }
        handle = v
    }

    deinit { if let handle { _ = nm_close(handle) } }

    public func close() throws {
        guard let h = handle else { return }
        handle = nil
        try check(nm_close(h))
    }

    public func info() throws -> VolumeInfo {
        var raw = nm_volinfo()
        try check(nm_info(try open(), &raw))
        let label = withUnsafeBytes(of: raw.label) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        return VolumeInfo(label: label, totalBytes: raw.total_bytes, freeBytes: raw.free_bytes)
    }

    /// Folders first, then by name the way Finder orders them.
    public func list(_ path: String) throws -> [Entry] {
        final class Box { var items: [Entry] = [] }
        let box = Box()
        let rc = nm_list(try open(), try resolve(path), { e, ctx in
            guard let e, let ctx else { return 0 }
            Unmanaged<Box>.fromOpaque(ctx).takeUnretainedValue().items.append(Entry(
                name: String(cString: e.pointee.name), isDirectory: e.pointee.is_dir != 0,
                size: e.pointee.size, modified: Date(timeIntervalSince1970: TimeInterval(e.pointee.mtime_unix))))
            return 0
        }, Unmanaged.passUnretained(box).toOpaque())
        try check(rc)
        return box.items.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public func stat(_ path: String) throws -> Entry {
        var e = nm_entry()
        try check(nm_stat(try open(), try resolve(path), &e))
        return Entry(name: (path as NSString).lastPathComponent, isDirectory: e.is_dir != 0, size: e.size,
                     modified: Date(timeIntervalSince1970: TimeInterval(e.mtime_unix)))
    }

    public func makeDirectory(_ path: String) throws {
        try check(nm_mkdir(try open(), try target(path)))
    }

    public func rename(_ from: String, to: String) throws {
        try check(nm_rename(try open(), try resolve(from), try target(to)))
    }

    /// True while the device behind this volume still answers (false after it was pulled out).
    public func isReachable() -> Bool {
        guard let handle else { return false }
        return nm_probe(handle) == NM_OK
    }

    /// Forces everything written so far onto the device.
    public func sync() throws {
        try check(nm_sync(try open()))
    }

    /// Writes `fd` (read from its current position to EOF) to a file at `path`.
    /// `size` is the expected length, used to refuse up front when it cannot fit.
    /// A failed or cancelled write leaves the volume as it was: when replacing, the new
    /// data goes to a temporary file first and the old file is removed only once the
    /// new one is complete. A folder is never replaced.
    public func write(to path: String, from fd: Int32, size: UInt64, replace: Bool, modified: Date? = nil,
                      progress: (UInt64) -> Void, isCancelled: () -> Bool) throws {
        let h = try open()
        let dest = try resolve(try target(path))
        var existing = nm_entry()
        let present = nm_stat(h, dest, &existing) == NM_OK
        if present && (!replace || existing.is_dir != 0) { throw VolumeError.exists }
        if size > (try info().freeBytes) { throw VolumeError.noSpace }
        let parent = (dest as NSString).deletingLastPathComponent
        let writePath = present
            ? (parent == "/" ? "" : parent) + "/.ntfsm-tmp-" + UUID().uuidString
            : dest

        var file: OpaquePointer?
        try check(nm_create(h, writePath, &file))
        var failure: VolumeError?
        var done: UInt64 = 0
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        while failure == nil {
            if isCancelled() { failure = .cancelled; break }
            let n = Darwin.read(fd, buffer, Self.bufferSize)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                failure = .io
                break
            }
            let written = nm_write(file, buffer, n, done)
            if written < 0 { failure = VolumeError(code: Int32(-written)); break }
            done += UInt64(n)
            progress(done)
        }
        if let modified { nm_set_mtime(file, Int64(modified.timeIntervalSince1970.rounded(.down))) }
        let closeRC = nm_close_file(file)
        if failure == nil && closeRC != NM_OK { failure = VolumeError(code: closeRC) }
        if failure == nil && present {
            // The new file is complete; only now let go of the old one.
            var rc = nm_remove(h, dest)
            if rc == NM_OK { rc = nm_rename(h, writePath, dest) }
            if rc != NM_OK { failure = VolumeError(code: rc) }
        }
        if let failure {
            _ = nm_remove(h, writePath)
            throw failure
        }
    }

    /// Copies the file at `path` into `fd`.
    public func read(_ path: String, to fd: Int32, progress: (UInt64) -> Void, isCancelled: () -> Bool) throws {
        var file: OpaquePointer?
        try check(nm_open_file(try open(), try resolve(path), &file))
        defer { _ = nm_close_file(file) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var done: UInt64 = 0
        while true {
            if isCancelled() { throw VolumeError.cancelled }
            let n = nm_read(file, buffer, Self.bufferSize, done)
            if n < 0 { throw VolumeError(code: Int32(-n)) }
            if n == 0 { break }
            var off = 0
            while off < Int(n) {
                let w = Darwin.write(fd, buffer + off, Int(n) - off)
                if w < 0 {
                    if errno == EINTR { continue }
                    throw errno == ENOSPC ? VolumeError.noSpace : VolumeError.io
                }
                off += w
            }
            done += UInt64(n)
            progress(done)
        }
    }

    // MARK: - Internals

    func open() throws -> OpaquePointer {
        guard let handle else { throw VolumeError.invalid }
        return handle
    }

    func check(_ rc: Int32) throws {
        if rc != NM_OK { throw VolumeError(code: rc) }
    }

    /// The spelling under which an existing item is stored. Windows writes names composed
    /// (NFC) and NTFS does not equate the two Unicode forms, so a name is tried as given,
    /// then composed, then decomposed. Returns `path` unchanged when nothing matches.
    func resolve(_ path: String) throws -> String {
        let h = try open()
        var e = nm_entry()
        var tried: [String] = []
        for candidate in [path, path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping] {
            if tried.contains(where: { Array($0.utf16) == Array(candidate.utf16) }) { continue }
            tried.append(candidate)
            if nm_stat(h, candidate, &e) == NM_OK { return candidate }
        }
        return path
    }

    /// Where a new item goes: the parent as stored on disk, the new name composed.
    func target(_ path: String) throws -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let leaf = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        let base = try resolve(parent.isEmpty ? "/" : parent)
        return base == "/" ? "/" + leaf : base + "/" + leaf
    }
}
