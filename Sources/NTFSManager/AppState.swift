import AppCore
import AppKit
import HelperProtocol
import Observation
import SwiftUI

struct ConflictPrompt: Identifiable {
    let id = UUID()
    let name: String
    let answer: (ConflictChoice) -> Void
}

/// Everything the window and the menu bar item share.
@MainActor @Observable
final class AppState {
    // NTFSM_SOCKET and NTFSM_DEMO_DEVICE are development switches: they point the app at
    // scripts/dev-demo.sh's helper, which serves a disk image instead of a real device.
    let client = HelperClient(socketPath: ProcessInfo.processInfo.environment["NTFSM_SOCKET"] ?? helperSocketPath,
                              expectedBuildId: HelperInstaller.bundledBuildId)
    let monitor = DeviceMonitor()
    let queue: TransferQueue
    var helperState: HelperState?
    var selectedID: String?
    var browser: BrowserModel?
    var formatTarget: Device?
    var conflict: ConflictPrompt?
    var notice: String?
    var isInstalling = false

    init() {
        queue = TransferQueue(client: client)
        queue.onConflict = { [weak self] name in
            await withCheckedContinuation { cont in
                guard let self else { return cont.resume(returning: .skip) }
                self.conflict = ConflictPrompt(name: name) { cont.resume(returning: $0) }
            }
        }
        monitor.start()
        if let demo = ProcessInfo.processInfo.environment["NTFSM_DEMO_DEVICE"] {
            monitor.extraDevices = [Device(id: demo, wholeDisk: demo, name: "DEMO", vendor: "Obraz dysku",
                                           sizeBytes: 256 << 20, isNTFS: true)]
        }
        Task { await checkHelper(); await devicesChanged() }
    }

    var selectedDevice: Device? { monitor.devices.first { $0.id == selectedID } }

    func checkHelper() async {
        helperState = await client.state()
    }

    func select(_ id: String?) async {
        selectedID = id
        guard let device = selectedDevice, device.isNTFS, helperState == .ready else {
            browser = nil
            return
        }
        if browser?.device != device {
            let model = BrowserModel(device: device, client: client)
            browser = model
            await model.reload()
        }
    }

    /// Keeps the selection valid as disks come and go.
    func devicesChanged() async {
        if let id = selectedID, !monitor.devices.contains(where: { $0.id == id }) {
            await select(monitor.devices.first?.id)
        } else if selectedID == nil, let first = monitor.devices.first {
            await select(first.id)
        } else if browser == nil {
            await select(selectedID)
        }
    }

    func installHelper() async {
        isInstalling = true
        defer { isInstalling = false }
        do {
            try await Task.detached { try HelperInstaller.install() }.value
            for _ in 0..<20 {
                await checkHelper()
                if helperState == .ready { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            await select(selectedID ?? monitor.devices.first?.id)
        } catch let failure as HelperInstaller.Failure {
            notice = failure.message
        } catch {
            notice = "Instalacja nie powiodła się."
        }
    }

    func uninstallHelper() async {
        do {
            try await Task.detached { try HelperInstaller.uninstall() }.value
            browser = nil
            await checkHelper()
        } catch let failure as HelperInstaller.Failure {
            notice = failure.message
        } catch {
            notice = "Odinstalowanie nie powiodło się."
        }
    }

    func upload(_ urls: [URL]) async {
        guard let browser else { return }
        await queue.upload(urls, to: browser.device, folder: browser.path)
        await browser.reload()
    }

    func download(_ entries: [EntryDTO], to directory: URL) async {
        guard let browser else { return }
        await queue.download(entries, from: browser.device, folder: browser.path, to: directory)
    }

    func eject(_ device: Device) async {
        do {
            try await client.eject(device.id)
            if selectedID == device.id { browser = nil }
        } catch {
            notice = polishMessage(for: error)
        }
    }

    /// Returns nil on success, otherwise a message for the user.
    func format(_ device: Device, label: String) async -> String? {
        if browser?.device.wholeDisk == device.wholeDisk { browser = nil }
        do {
            let partition = try await client.format(wholeDisk: device.wholeDisk, label: label)
            // DiskArbitration needs a moment to notice the new file system.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(300))
                monitor.refresh()
                if monitor.devices.contains(where: { $0.id == partition && $0.isNTFS }) { break }
            }
            await select(partition)
            return nil
        } catch {
            return polishMessage(for: error)
        }
    }

    func showWindow(_ openWindow: OpenWindowAction) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
