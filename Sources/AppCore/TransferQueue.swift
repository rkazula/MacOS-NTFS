import Foundation
import HelperProtocol
import Observation

public enum ConflictChoice: Sendable { case replace, skip, keepBoth }

public struct TransferProgress: Equatable, Sendable {
    public var name: String
    public var done: UInt64
    public var total: UInt64
}

/// Copies files to and from a device one at a time, reporting progress and collecting errors.
@MainActor @Observable
public final class TransferQueue {
    public private(set) var current: TransferProgress?
    /// Messages (in Polish) for items that could not be copied.
    public private(set) var errors: [String] = []
    /// Asked when a file with the same name is already on the device.
    @ObservationIgnored public var onConflict: (String) async -> ConflictChoice = { _ in .keepBoth }
    @ObservationIgnored private let client: HelperClient
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var running: Task<Void, Never>?

    public init(client: HelperClient) { self.client = client }

    public var isRunning: Bool { current != nil }

    public func clearErrors() { errors = [] }

    public func cancel() {
        cancelled = true
        running?.cancel()
    }

    /// Uploads files and whole folders into `folder` on the device.
    public func upload(_ urls: [URL], to device: Device, folder: String) async {
        await perform {
            for url in urls {
                if self.cancelled { break }
                await self.uploadItem(url, device: device.id, folder: folder)
            }
        }
    }

    /// Downloads entries of `folder` into a directory on the Mac.
    public func download(_ entries: [EntryDTO], from device: Device, folder: String, to directory: URL) async {
        await perform {
            for entry in entries {
                if self.cancelled { break }
                await self.downloadItem(entry, device: device.id, folder: folder, into: directory)
            }
        }
    }

    private func perform(_ body: @escaping @MainActor () async -> Void) async {
        cancelled = false
        let task = Task { await body() }
        running = task
        await task.value
        running = nil
        current = nil
    }

    private func join(_ folder: String, _ name: String) -> String { folder == "/" ? "/" + name : folder + "/" + name }

    // MARK: Upload

    private func uploadItem(_ url: URL, device: String, folder: String) async {
        let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
        if WindowsName.isMacJunk(name) { return }
        if let problem = WindowsName.problem(in: name) {
            errors.append(polishMessage(problem, name: name))
            return
        }
        // Mac aliases and symbolic links mean nothing on Windows, and following them can loop.
        if (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
            errors.append("„\(name)”: to skrót (dowiązanie symboliczne) — pominięto.")
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            errors.append("„\(name)”: " + polishMessage(.localFile))
            return
        }
        let target = join(folder, name)
        if isDir.boolValue {
            do {
                try await client.makeDirectory(device, target)
            } catch HelperError.code(.exists) {
                // Merge into the folder that is already there.
            } catch {
                errors.append("„\(name)”: " + polishMessage(for: error))
                return
            }
            let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if cancelled { return }
                await uploadItem(child, device: device, folder: target)
            }
            return
        }

        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
        do {
            try await send(url, device: device, to: target, name: name, size: size, replace: false)
        } catch HelperError.code(.exists) {
            switch await onConflict(name) {
            case .skip:
                return
            case .replace:
                await sendReportingErrors(url, device: device, to: target, name: name, size: size, replace: true)
            case .keepBoth:
                for n in 2...999 {
                    let candidate = Self.numbered(name, n)
                    do {
                        try await send(url, device: device, to: join(folder, candidate), name: candidate, size: size, replace: false)
                        return
                    } catch HelperError.code(.exists) {
                        continue
                    } catch {
                        report(error, name: name)
                        return
                    }
                }
            }
        } catch {
            report(error, name: name)
        }
    }

    private func sendReportingErrors(_ url: URL, device: String, to path: String, name: String, size: UInt64, replace: Bool) async {
        do { try await send(url, device: device, to: path, name: name, size: size, replace: replace) } catch { report(error, name: name) }
    }

    private func send(_ url: URL, device: String, to path: String, name: String, size: UInt64, replace: Bool) async throws {
        current = TransferProgress(name: name, done: 0, total: size)
        try await client.upload(device, local: url, to: path, replace: replace) { [weak self] bytes in
            Task { @MainActor in self?.advance(name: name, to: bytes) }
        }
    }

    // MARK: Download

    private func downloadItem(_ entry: EntryDTO, device: String, folder: String, into directory: URL) async {
        let source = join(folder, entry.name)
        if entry.isDirectory {
            let local = directory.appendingPathComponent(entry.name)
            do {
                try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                for child in try await client.list(device, source) {
                    if cancelled { return }
                    await downloadItem(child, device: device, folder: source, into: local)
                }
            } catch {
                report(error, name: entry.name)
            }
            return
        }
        var local = directory.appendingPathComponent(entry.name)
        var n = 2
        while FileManager.default.fileExists(atPath: local.path) {
            local = directory.appendingPathComponent(Self.numbered(entry.name, n))
            n += 1
        }
        current = TransferProgress(name: entry.name, done: 0, total: entry.size)
        do {
            try await client.download(device, source, to: local) { [weak self] bytes in
                Task { @MainActor in self?.advance(name: entry.name, to: bytes) }
            }
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: entry.modified)], ofItemAtPath: local.path)
        } catch {
            report(error, name: entry.name)
        }
    }

    // MARK: Helpers

    private func advance(name: String, to bytes: UInt64) {
        guard var c = current, c.name == name, bytes > c.done else { return }
        c.done = bytes
        current = c
    }

    private func report(_ error: Error, name: String) {
        if cancelled || (error as? HelperError) == .code(.cancelled) || error is CancellationError { return }
        errors.append("„\(name)”: " + polishMessage(for: error))
    }

    /// "a.txt", 2 -> "a (2).txt"; "README", 2 -> "README (2)".
    static func numbered(_ name: String, _ n: Int) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        if ext.isEmpty || base.isEmpty { return "\(name) (\(n))" }
        return "\(base) (\(n)).\(ext)"
    }
}
