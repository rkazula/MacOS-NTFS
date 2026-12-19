import AppCore
import SwiftUI

/// The menu under the disk icon in the menu bar.
struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if state.monitor.devices.isEmpty {
            Text("Brak podłączonych nośników")
        } else {
            Section("Urządzenia") {
                ForEach(state.monitor.devices) { device in
                    if device.isNTFS {
                        Button("\(device.name) — \(formatBytes(device.sizeBytes)) NTFS") { open(device) }
                    } else {
                        Menu("\(device.name) — \(formatBytes(device.sizeBytes)), inny format") {
                            Button("Sformatuj do NTFS…") {
                                open(device)
                                state.formatTarget = device
                            }
                        }
                    }
                }
            }
        }
        Divider()
        Button("Otwórz okno") { state.showWindow(openWindow) }
        if state.helperState == .ready || state.helperState == .versionMismatch {
            Button("Odinstaluj pomocnika…") { Task { await state.uninstallHelper() } }
        }
        Divider()
        Button("Zakończ") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func open(_ device: Device) {
        state.showWindow(openWindow)
        Task { await state.select(device.id) }
    }
}
