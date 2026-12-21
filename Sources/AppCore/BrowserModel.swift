import Foundation
import HelperProtocol
import Observation

/// The contents of one folder on one device, and the actions on it.
@MainActor @Observable
public final class BrowserModel {
    public let device: Device
    public private(set) var path = "/"
    public private(set) var entries: [EntryDTO] = []
    public private(set) var info: VolumeInfoDTO?
    /// A message for the user, in Polish; nil when the last action succeeded.
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var needsRepair = false
    @ObservationIgnored private let client: HelperClient

    public init(device: Device, client: HelperClient) {
        self.device = device
        self.client = client
    }

    public func childPath(_ name: String) -> String { path == "/" ? "/" + name : path + "/" + name }
    public var canGoUp: Bool { path != "/" }

    public func reload() async {
        await run {
            self.entries = try await self.client.list(self.device.id, self.path)
            self.info = try await self.client.info(self.device.id)
        }
    }

    public func open(_ entry: EntryDTO) async {
        guard entry.isDirectory else { return }
        let previous = path
        path = childPath(entry.name)
        await reload()
        if error != nil { path = previous }
    }

    public func goUp() async {
        guard canGoUp else { return }
        path = (path as NSString).deletingLastPathComponent
        await reload()
    }

    public func delete(_ items: [EntryDTO]) async {
        await run {
            for item in items { try await self.client.remove(self.device.id, self.childPath(item.name)) }
        }
        await reloadKeepingError()
    }

    public func newFolder(_ name: String) async {
        if let problem = WindowsName.problem(in: name) { error = polishMessage(problem, name: name); return }
        await run { try await self.client.makeDirectory(self.device.id, self.childPath(name)) }
        await reloadKeepingError()
    }

    public func rename(_ entry: EntryDTO, to name: String) async {
        if let problem = WindowsName.problem(in: name) { error = polishMessage(problem, name: name); return }
        await run { try await self.client.rename(self.device.id, self.childPath(entry.name), to: self.childPath(name)) }
        await reloadKeepingError()
    }

    /// Repairs a volume Windows left open (after the user agreed) and shows its contents.
    public func repair() async {
        await run { try await self.client.repair(self.device.id) }
        if error == nil { await reload() }
    }

    public func clearError() { error = nil }

    private func run(_ body: @escaping () async throws -> Void) async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await body()
            error = nil
            needsRepair = false
        } catch {
            self.error = polishMessage(for: error)
            if case HelperError.code(.unclean) = error { needsRepair = true }
        }
    }

    private func reloadKeepingError() async {
        let kept = error
        await reload()
        if let kept { error = kept }
    }
}
