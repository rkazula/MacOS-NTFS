import AppCore
import Foundation
import HelperDaemon
import HelperProtocol
import NTFSCore
import Testing
import TestSupport

final class MapPolicy: DevicePolicy, @unchecked Sendable {
    let map: [String: String]
    init(_ map: [String: String]) { self.map = map }
    func resolve(_ device: String) -> String? { map[device] }
}

struct NoDisks: DiskTool {
    func unmount(_ device: String) throws {}
    func eject(_ wholeDisk: String) throws {}
    func unmountDisk(_ wholeDisk: String) throws {}
    func partition(_ wholeDisk: String, scheme: PartitionScheme) throws -> String { throw VolumeError.invalid }
    func sizeBytes(_ wholeDisk: String) throws -> UInt64 { 0 }
}

struct Rig {
    let server: Server
    let client: HelperClient
    let image: URL
    let device = Device(id: "img1", wholeDisk: "img1", name: "TEST", vendor: "Test", sizeBytes: 64 << 20, isNTFS: true)

    /// Builds the rig off the main actor: it runs external tools and must not block it.
    static func make(sizeMB: Int = 64, buildId: String = "b1", expected: String = "b1") async throws -> Rig {
        try await Task.detached { try Rig(sizeMB: sizeMB, buildId: buildId, expected: expected) }.value
    }

    private init(sizeMB: Int, buildId: String, expected: String) throws {
        image = try TestImage.make(sizeMB: sizeMB)
        let socket = shortSocketPath()
        server = Server(socketPath: socket, allowedUID: getuid(), policy: MapPolicy(["img1": image.path]),
                        disks: NoDisks(), idleClose: 0.3, buildId: buildId, mkntfsPath: TestImage.mkntfs)
        try server.start()
        client = HelperClient(socketPath: socket, expectedBuildId: expected)
    }

    /// Closes the volume and lists what macOS itself sees on the image, as relative paths.
    func seenByMacOS() async throws -> [String: String] {
        try await Task.detached { try self.readBack() }.value
    }

    private func readBack() throws -> [String: String] {
        server.stop()
        var result: [String: String] = [:]
        try TestImage.macOSRead(image) { mount in
            let base = mount.resolvingSymlinksInPath().path
            let e = FileManager.default.enumerator(at: mount, includingPropertiesForKeys: [.isRegularFileKey])!
            for case let url as URL in e {
                let rel = String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
                let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                result[rel.precomposedStringWithCanonicalMapping] = isFile ? try TestImage.sha256(of: url) : "dir"
            }
        }
        return result
    }
}

private func write(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

@Suite struct HelperClientTests {
    @Test func stateNotInstalled() async {
        let client = HelperClient(socketPath: "/tmp/nm-missing-\(getpid()).sock", expectedBuildId: "x")
        let started = Date()
        #expect(await client.state() == .notInstalled)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func stateVersionMismatch() async throws {
        let rig = try await Rig.make(buildId: "old", expected: "new"); defer { rig.server.stop() }
        #expect(await rig.client.state() == .versionMismatch)
    }

    @Test func stateReady() async throws {
        let rig = try await Rig.make(); defer { rig.server.stop() }
        #expect(await rig.client.state() == .ready)
    }

    @Test func errorsCarryTheHelperCode() async throws {
        let rig = try await Rig.make(); defer { rig.server.stop() }
        await #expect(throws: HelperError.code(.notFound)) { try await rig.client.remove("img1", "/nie-ma") }
        await #expect(throws: HelperError.code(.notAllowed)) { _ = try await rig.client.list("disk0s1", "/") }
    }

    @Test func cancelledBeforeSendingDoesNothing() async throws {
        let rig = try await Rig.make()
        let url = try TestImage.tempDir().appendingPathComponent("x.bin")
        try TestImage.randomData(1 << 20).write(to: url)
        let task = Task { () async throws -> Void in
            while !Task.isCancelled { await Task.yield() }
            try await rig.client.upload("img1", local: url, to: "/x.bin", replace: false) { _ in }
        }
        task.cancel()
        await #expect(throws: HelperError.code(.cancelled)) { try await task.value }
        let left = try await rig.seenByMacOS()
        #expect(left.isEmpty)
    }

    @Test func reconnectsAfterHelperRestart() async throws {
        let image = try TestImage.make()
        let socket = shortSocketPath()
        func makeServer() -> Server {
            Server(socketPath: socket, allowedUID: getuid(), policy: MapPolicy(["img1": image.path]),
                   disks: NoDisks(), idleClose: 0.3, buildId: "b", mkntfsPath: TestImage.mkntfs)
        }
        let first = makeServer()
        try first.start()
        let client = HelperClient(socketPath: socket, expectedBuildId: "b")
        try await client.makeDirectory("img1", "/A")
        first.stop()
        await #expect(throws: HelperError.unavailable) { _ = try await client.list("img1", "/") }
        let second = makeServer()
        try second.start(); defer { second.stop() }
        #expect(try await client.list("img1", "/").map(\.name) == ["A"])
    }
}

@Suite struct TransferQueueTests {
    @Test @MainActor func uploadFolderTree() async throws {
        let rig = try await Rig.make()
        let src = try TestImage.tempDir().appendingPathComponent("Wakacje")
        try write("jeden", src.appendingPathComponent("a.txt"))
        try write("dwa", src.appendingPathComponent("Zdjęcia/plaża.jpg"))
        try write("śmieć", src.appendingPathComponent(".DS_Store"))
        try write("śmieć", src.appendingPathComponent("Zdjęcia/._plaża.jpg"))
        let single = try TestImage.tempDir().appendingPathComponent("osobny.bin")
        try TestImage.randomData(2 << 20).write(to: single)

        let queue = TransferQueue(client: rig.client)
        await queue.upload([src, single], to: rig.device, folder: "/")
        #expect(queue.errors.isEmpty)
        #expect(queue.current == nil)

        let seen = try await rig.seenByMacOS()
        #expect(Set(seen.keys) == ["Wakacje", "Wakacje/a.txt", "Wakacje/Zdjęcia", "Wakacje/Zdjęcia/plaża.jpg", "osobny.bin"])
        #expect(seen["Wakacje/Zdjęcia/plaża.jpg"] == TestImage.sha256(Data("dwa".utf8)))
        #expect(try seen["osobny.bin"] == TestImage.sha256(of: single))
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func symlinksAreSkipped() async throws {
        let rig = try await Rig.make()
        let src = try TestImage.tempDir().appendingPathComponent("Folder")
        try write("treść", src.appendingPathComponent("a.txt"))
        try FileManager.default.createSymbolicLink(at: src.appendingPathComponent("pętla"), withDestinationURL: src)
        try FileManager.default.createSymbolicLink(at: src.appendingPathComponent("skrót.txt"),
                                                   withDestinationURL: src.appendingPathComponent("a.txt"))
        let queue = TransferQueue(client: rig.client)
        await queue.upload([src], to: rig.device, folder: "/")
        #expect(queue.errors.count == 2)
        #expect(queue.errors.allSatisfy { $0.contains("skrót") })
        let seen = try await rig.seenByMacOS()
        #expect(Set(seen.keys) == ["Folder", "Folder/a.txt"])
    }

    @Test @MainActor func conflictChoices() async throws {
        let rig = try await Rig.make()
        let dir = try TestImage.tempDir()
        let a = dir.appendingPathComponent("a.txt"), noExt = dir.appendingPathComponent("README")
        try write("pierwszy", a)
        try write("r1", noExt)
        let queue = TransferQueue(client: rig.client)
        await queue.upload([a, noExt], to: rig.device, folder: "/")

        try write("drugi", a)
        var asked: [String] = []
        queue.onConflict = { name in asked.append(name); return .keepBoth }
        await queue.upload([a, noExt], to: rig.device, folder: "/")
        await queue.upload([a], to: rig.device, folder: "/")
        #expect(asked == ["a.txt", "README", "a.txt"])

        try write("trzeci", a)
        queue.onConflict = { _ in .skip }
        await queue.upload([a], to: rig.device, folder: "/")
        try write("czwarty", noExt)
        queue.onConflict = { _ in .replace }
        await queue.upload([noExt], to: rig.device, folder: "/")
        #expect(queue.errors.isEmpty)

        let seen = try await rig.seenByMacOS()
        #expect(Set(seen.keys) == ["a.txt", "a (2).txt", "a (3).txt", "README", "README (2)"])
        #expect(seen["a.txt"] == TestImage.sha256(Data("pierwszy".utf8)))
        #expect(seen["a (2).txt"] == TestImage.sha256(Data("drugi".utf8)))
        #expect(seen["README"] == TestImage.sha256(Data("czwarty".utf8)))
    }

    @Test @MainActor func invalidNameSkippedWithError() async throws {
        let rig = try await Rig.make()
        let dir = try TestImage.tempDir()
        let bad = dir.appendingPathComponent("a:b.txt"), bad2 = dir.appendingPathComponent("pytanie?.txt")
        let good = dir.appendingPathComponent("dobry.txt")
        for u in [bad, bad2, good] { try write("x", u) }
        let queue = TransferQueue(client: rig.client)
        await queue.upload([bad, bad2, good], to: rig.device, folder: "/")
        #expect(queue.errors.count == 2)
        #expect(queue.errors.allSatisfy { $0.contains("Windows") })
        let kept = try await rig.seenByMacOS()
        #expect(Set(kept.keys) == ["dobry.txt"])
    }

    @Test @MainActor func downloadTree() async throws {
        let rig = try await Rig.make(); defer { rig.server.stop() }
        let big = TestImage.randomData(3 << 20)
        try await rig.client.makeDirectory("img1", "/Dok")
        try await rig.client.makeDirectory("img1", "/Dok/Pod")
        let tmp = try TestImage.tempDir()
        try big.write(to: tmp.appendingPathComponent("duży.bin"))
        try write("mały", tmp.appendingPathComponent("mały.txt"))
        try await rig.client.upload("img1", local: tmp.appendingPathComponent("duży.bin"), to: "/Dok/Pod/duży.bin", replace: false) { _ in }
        try await rig.client.upload("img1", local: tmp.appendingPathComponent("mały.txt"), to: "/Dok/mały.txt", replace: false) { _ in }

        let dest = try TestImage.tempDir()
        try write("zajęte", dest.appendingPathComponent("Dok/mały.txt")) // local name clash
        let queue = TransferQueue(client: rig.client)
        let entries = try await rig.client.list("img1", "/")
        await queue.download(entries, from: rig.device, folder: "/", to: dest)
        #expect(queue.errors.isEmpty)
        #expect(try Data(contentsOf: dest.appendingPathComponent("Dok/Pod/duży.bin")) == big)
        #expect(try String(contentsOf: dest.appendingPathComponent("Dok/mały.txt"), encoding: .utf8) == "zajęte")
        #expect(try String(contentsOf: dest.appendingPathComponent("Dok/mały (2).txt"), encoding: .utf8) == "mały")
    }

    @Test @MainActor func cancelTransfer() async throws {
        let rig = try await Rig.make(sizeMB: 512)
        let url = try TestImage.tempDir().appendingPathComponent("wielki.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 400 << 20)
        try h.close()
        let queue = TransferQueue(client: rig.client)
        let job = Task { await queue.upload([url], to: rig.device, folder: "/") }
        while queue.current == nil || queue.current!.done == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(queue.current?.name == "wielki.bin")
        #expect(queue.current?.total == 400 << 20)
        queue.cancel()
        await job.value
        #expect(queue.current == nil)
        #expect(queue.errors.isEmpty)
        let left = try await rig.seenByMacOS()
        #expect(left.isEmpty)
    }

    @Test @MainActor func fullDiskIsReported() async throws {
        let rig = try await Rig.make(sizeMB: 16)
        let url = try TestImage.tempDir().appendingPathComponent("za-duży.bin")
        try Data(count: 32 << 20).write(to: url)
        let queue = TransferQueue(client: rig.client)
        await queue.upload([url], to: rig.device, folder: "/")
        #expect(queue.errors.count == 1)
        #expect(queue.errors.first?.contains("miejsca") == true)
        let left = try await rig.seenByMacOS()
        #expect(left.isEmpty)
    }
}

@Suite struct BrowserModelTests {
    @Test @MainActor func browserNavigation() async throws {
        let rig = try await Rig.make(); defer { rig.server.stop() }
        let model = BrowserModel(device: rig.device, client: rig.client)
        await model.reload()
        #expect(model.entries.isEmpty)
        #expect(model.info?.label == "TEST")

        await model.newFolder("Zdjęcia")
        await model.newFolder("Inne")
        #expect(model.entries.map(\.name) == ["Inne", "Zdjęcia"])
        #expect(model.error == nil)

        await model.open(model.entries[1])
        #expect(model.path == "/Zdjęcia")
        #expect(model.entries.isEmpty)
        await model.newFolder("Lato")
        #expect(model.childPath("Lato") == "/Zdjęcia/Lato")
        await model.goUp()
        #expect(model.path == "/")

        await model.rename(model.entries[0], to: "Różne")
        #expect(model.entries.map(\.name) == ["Różne", "Zdjęcia"])
        await model.delete([model.entries[1]])
        #expect(model.entries.map(\.name) == ["Różne"])
    }

    @Test @MainActor func invalidNamesNeverReachTheHelper() async throws {
        let rig = try await Rig.make(); defer { rig.server.stop() }
        let model = BrowserModel(device: rig.device, client: rig.client)
        await model.newFolder("zły:folder")
        #expect(model.error?.contains("Windows") == true)
        #expect(model.entries.isEmpty)
        await model.newFolder("Dobry")
        #expect(model.error == nil)
        await model.newFolder("dobry")
        #expect(model.error?.contains("już istnieje") == true)
    }

    @Test @MainActor func helperGoneShowsMessage() async throws {
        let rig = try await Rig.make()
        let model = BrowserModel(device: rig.device, client: rig.client)
        await model.reload()
        rig.server.stop()
        await model.reload()
        #expect(model.error != nil)
    }
}

@Suite struct DeviceListTests {
    private func disk(_ name: String, whole: Bool, kind: String? = nil, volume: String? = nil,
                      isInternal: Bool = false, proto: String = "USB", size: UInt64 = 32_000_000_000) -> [String: Any] {
        var d: [String: Any] = ["DAMediaBSDName": name, "DAMediaWhole": whole, "DADeviceInternal": isInternal,
                                "DADeviceProtocol": proto, "DAMediaSize": NSNumber(value: size),
                                "DADeviceVendor": "Kingston ", "DADeviceModel": "DataTraveler"]
        if let kind { d["DAVolumeKind"] = kind }
        if let volume { d["DAVolumeName"] = volume }
        return d
    }

    @Test func ntfsPartitionIsListedByVolume() {
        let list = devices(from: [disk("disk4", whole: true), disk("disk4s1", whole: false, kind: "ntfs", volume: "KINGSTON")])
        #expect(list == [Device(id: "disk4s1", wholeDisk: "disk4", name: "KINGSTON", vendor: "Kingston DataTraveler",
                                sizeBytes: 32_000_000_000, isNTFS: true)])
    }

    @Test func otherFilesystemIsOfferedForFormatting() {
        let list = devices(from: [disk("disk5", whole: true), disk("disk5s1", whole: false, kind: "exfat", volume: "SANDISK")])
        #expect(list.count == 1)
        #expect(list[0].id == "disk5")
        #expect(!list[0].isNTFS)
        #expect(list[0].name == "SANDISK")
    }

    @Test func internalAndImageDisksAreHidden() {
        let list = devices(from: [
            disk("disk0", whole: true, isInternal: true), disk("disk0s2", whole: false, kind: "apfs", isInternal: true),
            disk("disk7", whole: true, proto: "Virtual Interface"), disk("disk7s1", whole: false, kind: "ntfs", proto: "Virtual Interface"),
        ])
        #expect(list.isEmpty)
    }

    @Test func unpartitionedNTFSAndBlankDisk() {
        let list = devices(from: [disk("disk6", whole: true, kind: "ntfs", volume: "CAŁY"), disk("disk8", whole: true)])
        #expect(list.map(\.id) == ["disk6", "disk8"])
        #expect(list.map(\.isNTFS) == [true, false])
        #expect(list[1].name == "Kingston DataTraveler")
    }
}

@Suite struct InstallerTests {
    @Test func scriptInstallsHelperForTheUser() {
        let script = HelperInstaller.installScript(resources: "/Applications/NTFS Manager.app/Contents/Resources",
                                                   uid: 501, buildId: "abc123")
        #expect(script.contains("'/Applications/NTFS Manager.app/Contents/Resources/ntfshelperd'"))
        #expect(script.contains("/Library/PrivilegedHelperTools/com.ntfsmanager.helper"))
        #expect(script.contains("/Library/PrivilegedHelperTools/ntfsmanager-mkntfs"))
        #expect(script.contains("<string>501</string>"))
        #expect(script.contains("<string>abc123</string>"))
        #expect(script.contains("launchctl bootstrap system /Library/LaunchDaemons/com.ntfsmanager.helper.plist"))
        #expect(script.hasPrefix("set -e"))
    }

    @Test func pathsWithQuotesAreEscaped() {
        let script = HelperInstaller.installScript(resources: "/tmp/it's here", uid: 501, buildId: "b")
        #expect(script.contains(#"'/tmp/it'\''s here/ntfshelperd'"#))
    }

    @Test func uninstallRemovesEverything() {
        let script = HelperInstaller.uninstallScript()
        #expect(script.contains("launchctl bootout system/com.ntfsmanager.helper"))
        for path in ["/Library/LaunchDaemons/com.ntfsmanager.helper.plist",
                     "/Library/PrivilegedHelperTools/com.ntfsmanager.helper",
                     "/Library/PrivilegedHelperTools/ntfsmanager-mkntfs"] {
            #expect(script.contains("rm -f \(path)"))
        }
    }
}

@Suite struct InstallerPrivilegeTests {
    /// The script must reach the shell exactly as written, without ever being stored in a file
    /// another process could swap before root runs it.
    @Test func scriptTravelsInlineAndIntact() throws {
        let script = "printf '%s' \"a 'b' \\\\ $HOME\"\nprintf ' <%s>' 'c\"d'"
        let apple = HelperInstaller.appleScript(running: script, asAdministrator: false)
        #expect(!apple.contains("/tmp") && !apple.contains("install.sh"))
        let out = try TestImage.run("/usr/bin/osascript", ["-e", apple])
        #expect(out.trimmingCharacters(in: .newlines) == "a 'b' \\ \(NSHomeDirectory()) <c\"d>")
        #expect(HelperInstaller.appleScript(running: "true", asAdministrator: true).hasSuffix("with administrator privileges"))
    }
}

@Suite struct RepairTests {
    @Test @MainActor func uncleanStickOffersRepair() async throws {
        let rig = try await Rig.make()
        try TestImage.makeJournalUnclean(rig.image)
        let model = BrowserModel(device: rig.device, client: rig.client)
        await model.reload()
        #expect(model.needsRepair)
        #expect(model.error?.contains("Windows") == true)
        await model.repair()
        #expect(!model.needsRepair)
        #expect(model.error == nil)
        #expect(model.info != nil)
    }
}

@Suite struct DateTests {
    @Test @MainActor func modificationDatesSurviveBothWays() async throws {
        let rig = try await Rig.make(); defer { rig.server.stop() }
        let when = Date(timeIntervalSince1970: 1_450_000_000)
        let src = try TestImage.tempDir().appendingPathComponent("foto.jpg")
        try Data("foto".utf8).write(to: src)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: src.path)
        let queue = TransferQueue(client: rig.client)
        await queue.upload([src], to: rig.device, folder: "/")
        let entries = try await rig.client.list("img1", "/")
        #expect(entries.first?.modified == when.timeIntervalSince1970)
        let dest = try TestImage.tempDir()
        await queue.download(entries, from: rig.device, folder: "/", to: dest)
        let attrs = try FileManager.default.attributesOfItem(atPath: dest.appendingPathComponent("foto.jpg").path)
        #expect(attrs[.modificationDate] as? Date == when)
        #expect(queue.errors.isEmpty)
    }

    @Test @MainActor func replacingAFolderWithAFileIsReported() async throws {
        let rig = try await Rig.make()
        try await rig.client.makeDirectory("img1", "/Photos")
        try await rig.client.makeDirectory("img1", "/Photos/Lato")
        let src = try TestImage.tempDir().appendingPathComponent("photos")
        try Data("x".utf8).write(to: src)
        let queue = TransferQueue(client: rig.client)
        queue.onConflict = { _ in .replace }
        await queue.upload([src], to: rig.device, folder: "/")
        #expect(queue.errors.count == 1)
        let seen = try await rig.seenByMacOS()
        #expect(Set(seen.keys) == ["Photos", "Photos/Lato"])
    }
}

@Suite struct MessageTests {
    @Test func everyErrorHasAPolishMessage() {
        let codes: [ErrorCode] = [.notAllowed, .hibernated, .busy, .notFound, .exists, .invalidName, .noSpace,
                                  .notEmpty, .deviceGone, .cancelled, .io, .badRequest]
        for c in codes { #expect(!polishMessage(.code(c)).isEmpty) }
        #expect(polishMessage(.code(.hibernated)).contains("szybkie uruchamianie"))
        #expect(polishMessage(.unavailable).contains("pomocnik"))
    }
}
