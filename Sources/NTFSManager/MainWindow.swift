import AppCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        // The status bar is a safe-area inset, not a VStack sibling: inside a VStack the split
        // view overflows the window and its top (sidebar rows, error banner) hides under the toolbar.
        NavigationSplitView {
            List(selection: Binding(get: { state.selectedID },
                                    set: { id in Task { await state.select(id) } })) {
                Section("Urządzenia") {
                    ForEach(state.monitor.devices) { device in
                        DeviceRow(device: device).tag(device.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
            .overlay {
                if state.monitor.devices.isEmpty {
                    Text("Podłącz pendrive\nlub dysk zewnętrzny")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
            }
        } detail: {
            detail
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                StatusBar()
            }
            .background(.bar)
        }
        .task(id: state.monitor.devices) { await state.devicesChanged() }
        .sheet(item: $state.formatTarget) { device in
            FormatSheet(device: device).environment(state)
        }
        .alert("Plik „\(state.conflict?.name ?? "")” już jest na nośniku",
               isPresented: Binding(get: { state.conflict != nil }, set: { _ in })) {
            Button("Zastąp") { answer(.replace) }
            Button("Zachowaj oba") { answer(.keepBoth) }
            Button("Pomiń", role: .cancel) { answer(.skip) }
        }
        .alert("NTFS Manager", isPresented: Binding(get: { state.notice != nil }, set: { if !$0 { state.notice = nil } })) {
            Button("OK") { state.notice = nil }
        } message: {
            Text(state.notice ?? "")
        }
    }

    private func answer(_ choice: ConflictChoice) {
        let prompt = state.conflict
        state.conflict = nil
        prompt?.answer(choice)
    }

    @ViewBuilder private var detail: some View {
        if state.helperState == nil {
            ProgressView()
        } else if state.helperState != .ready {
            InstallView()
        } else if let device = state.selectedDevice {
            if device.isNTFS, let browser = state.browser {
                FileListView(browser: browser)
            } else if device.isNTFS {
                ProgressView()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "externaldrive.badge.questionmark").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("„\(device.name)” nie jest w formacie NTFS").font(.title3)
                    Text("Aby używać tego nośnika w programie, sformatuj go. Wszystkie dane na nim zostaną usunięte.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                    Button("Sformatuj do NTFS…") { state.formatTarget = device }
                }
                .padding()
            }
        } else {
            Text("Wybierz urządzenie z listy").foregroundStyle(.secondary)
        }
    }
}

struct DeviceRow: View {
    @Environment(AppState.self) private var state
    let device: Device

    var body: some View {
        HStack {
            Image(systemName: device.isNTFS ? "externaldrive.fill" : "externaldrive")
                .foregroundStyle(device.isNTFS ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                Text("\(formatBytes(device.sizeBytes)) · \(device.isNTFS ? "NTFS" : "inny format")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            Button("Sformatuj do NTFS…") { state.formatTarget = device }
            if device.isNTFS { Button("Wysuń") { Task { await state.eject(device) } } }
        }
    }
}

/// Transfer progress on the left, free space on the right.
struct StatusBar: View {
    @Environment(AppState.self) private var state
    @Local private var showErrors = false

    var body: some View {
        HStack(spacing: 10) {
            if let current = state.queue.current {
                Text("Kopiowanie: \(current.name)").lineLimit(1).truncationMode(.middle)
                ProgressView(value: Double(current.done), total: Double(max(current.total, 1))).frame(width: 160)
                Text("\(Int(Double(current.done) / Double(max(current.total, 1)) * 100))%").monospacedDigit()
                Button("Anuluj") { state.queue.cancel() }
                Label("Nie wyjmuj nośnika", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if !state.queue.errors.isEmpty {
                Button("Nie skopiowano: \(state.queue.errors.count)") { showErrors = true }
                    .popover(isPresented: $showErrors) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(state.queue.errors.enumerated()), id: \.offset) { Text($0.element) }
                            Button("Zamknij") { state.queue.clearErrors(); showErrors = false }
                        }
                        .padding().frame(maxWidth: 460)
                    }
            }
            Spacer()
            if let info = state.browser?.info {
                Text("Wolne \(formatBytes(info.freeBytes)) z \(formatBytes(info.totalBytes))").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 30)
    }
}
