import CryptoKit
import CTestSupport
import Foundation

public struct ToolError: Error, CustomStringConvertible {
    public let description: String
}

/// Scratch NTFS images for tests, plus an independent read-back through macOS's own driver.
public enum TestImage {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    public static var mkntfs: String { root.appendingPathComponent("build/engine/sbin/mkntfs").path }
    private static let attachLock = NSLock()

    @discardableResult
    public static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        // waitUntilExit spins the run loop, which would let other main-thread work run
        // in the middle of this call; wait on a semaphore instead.
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard p.terminationStatus == 0 else {
            throw ToolError(description: "\(tool) \(args.joined(separator: " ")) failed: "
                + String(decoding: errData, as: UTF8.self) + String(decoding: data, as: UTF8.self))
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ntfsm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A blank (sparse) image file of the given size.
    public static func blank(sizeMB: Int) throws -> URL {
        let url = try tempDir().appendingPathComponent("disk.img")
        try run("/usr/sbin/mkfile", ["-n", "\(sizeMB)m", url.path])
        return url
    }

    /// A freshly formatted NTFS image.
    public static func make(sizeMB: Int = 64, label: String = "TEST") throws -> URL {
        let url = try blank(sizeMB: sizeMB)
        try run(mkntfs, ["-F", "-Q", "-c", "4096", "-L", label, url.path])
        return url
    }

    /// Attaches an image as a raw device without mounting; returns e.g. "disk7".
    /// Leaves the volume's journal as Windows does when a stick is pulled out unsafely.
    public static func makeJournalUnclean(_ image: URL) throws {
        guard nmt_make_journal_unclean(image.path) == 0 else {
            throw NSError(domain: "TestImage", code: 1, userInfo: [NSLocalizedDescriptionKey: "could not dirty the journal"])
        }
    }

    public static func attachRaw(_ image: URL) throws -> String {
        attachLock.lock(); defer { attachLock.unlock() }
        let out = try run("/usr/bin/hdiutil", ["attach", "-nomount", "-imagekey",
                                               "diskimage-class=CRawDiskImage", image.path])
        guard let dev = out.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first,
              dev.hasPrefix("/dev/") else { throw ToolError(description: "no device in: \(out)") }
        return String(dev.dropFirst(5))
    }

    public static func detach(_ device: String) {
        _ = try? run("/usr/bin/hdiutil", ["detach", "/dev/\(device)", "-force"])
    }

    /// Simulates pulling the media out while it is in use: every open handle to the
    /// device starts failing, then the device disappears.
    public static func yank(_ device: String) {
        revoke("/dev/\(device)")
        detach(device)
    }

    /// Mounts the image read-only with macOS's built-in NTFS driver and hands over the mount point.
    public static func macOSRead(_ image: URL, _ body: (URL) throws -> Void) throws {
        let mountRoot = try tempDir()
        attachLock.lock()
        let plist: String
        do {
            plist = try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-plist",
                "-imagekey", "diskimage-class=CRawDiskImage", "-mountrandom", mountRoot.path, image.path])
            attachLock.unlock()
        } catch { attachLock.unlock(); throw error }
        let obj = try PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil)
        let entities = ((obj as? [String: Any])?["system-entities"] as? [[String: Any]]) ?? []
        let dev = entities.compactMap { $0["dev-entry"] as? String }.first
        defer { if let dev { _ = try? run("/usr/bin/hdiutil", ["detach", dev, "-force"]) } }
        guard let mount = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw ToolError(description: "macOS did not mount the image: \(plist)")
        }
        try body(URL(fileURLWithPath: mount))
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let chunk = h.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func randomData(_ count: Int) -> Data {
        var d = Data(count: count)
        d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
        return d
    }
}
