import AppCore
import AppKit
import HelperProtocol
import SwiftUI
import UniformTypeIdentifiers

/// The contents of the current folder, with upload, download, rename and delete.
struct FileListView: View {
    @Environment(AppState.self) private var state
    let browser: BrowserModel
    @Local private var selection: Set<String> = []
    @Local private var pendingDelete: [EntryDTO] = []
    @Local private var renaming: EntryDTO?
    @Local private var newName = ""
    @Local private var creatingFolder = false
    @Local private var dropTargeted = false

    private var selected: [EntryDTO] { browser.entries.filter { selection.contains($0.id) } }

    var body: some View {
        Table(browser.entries, selection: $selection) {
            TableColumn("Nazwa") { entry in
                Label(entry.name, systemImage: entry.isDirectory ? "folder.fill" : "doc")
                    .itemProvider { provider(for: entry) }
            }
            TableColumn("Rozmiar") { entry in
                Text(entry.isDirectory ? "—" : formatBytes(entry.size)).foregroundStyle(.secondary)
            }
            .width(90)
            TableColumn("Zmieniono") { entry in
                Text(Date(timeIntervalSince1970: entry.modified), format: .dateTime.day().month().year().hour().minute())
                    .foregroundStyle(.secondary)
            }
            .width(150)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            let items = browser.entries.filter { ids.contains($0.id) }
            if !items.isEmpty {
                Button("Zapisz na Macu…") { saveToMac(items) }
                if items.count == 1 { Button("Zmień nazwę…") { beginRename(items[0]) } }
                Divider()
                Button("Usuń…", role: .destructive) { pendingDelete = items }
            }
        } primaryAction: { ids in
            if let entry = browser.entries.first(where: { ids.contains($0.id) }), entry.isDirectory {
                selection = []
                Task { await browser.open(entry) }
            }
        }
        .onDeleteCommand { if !selected.isEmpty { pendingDelete = selected } }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await state.upload(files) }
            return true
        } isTargeted: { dropTargeted = $0 }
        // Shown over the table, not above it: on current macOS the table's scroll view draws
        // over views stacked above it or inset into it, which hid the error and the
        // "Napraw i otwórz" button.
        .overlay {
            if let error = browser.error {
                ErrorCard(message: error, needsRepair: browser.needsRepair, busy: browser.isLoading,
                          repair: { Task { await browser.repair() } },
                          dismiss: { browser.clearError() })
            } else if dropTargeted {
                RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).padding(4)
            } else if browser.entries.isEmpty && !browser.isLoading {
                Text("Folder jest pusty.\nPrzeciągnij tu pliki, aby je wgrać.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(browser.path == "/" ? browser.device.name : browser.device.name + browser.path.replacingOccurrences(of: "/", with: " / "))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { Task { await browser.goUp() } } label: { Label("Wstecz", systemImage: "chevron.left") }
                    .disabled(!browser.canGoUp)
            }
            ToolbarItemGroup {
                Button { creatingFolder = true; newName = "" } label: { Label("Nowy folder", systemImage: "folder.badge.plus") }
                Button { pickFiles() } label: { Label("Wgraj pliki…", systemImage: "square.and.arrow.down") }
                Button { Task { await browser.reload() } } label: { Label("Odśwież", systemImage: "arrow.clockwise") }
                Button { Task { await state.eject(browser.device) } } label: { Label("Wysuń", systemImage: "eject.fill") }
                    .disabled(state.queue.isRunning)
            }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } })) {
            Button("Usuń trwale", role: .destructive) {
                let items = pendingDelete
                pendingDelete = []
                selection = []
                Task { await browser.delete(items) }
            }
            Button("Anuluj", role: .cancel) { pendingDelete = [] }
        } message: {
            Text("Tej operacji nie można cofnąć.")
        }
        .alert("Nowy folder", isPresented: $creatingFolder) {
            TextField("Nazwa", text: $newName)
            Button("Utwórz") { let name = newName; Task { await browser.newFolder(name) } }
            Button("Anuluj", role: .cancel) {}
        }
        .alert("Zmień nazwę", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nazwa", text: $newName)
            Button("Zmień") {
                if let entry = renaming { let name = newName; Task { await browser.rename(entry, to: name) } }
                renaming = nil
            }
            Button("Anuluj", role: .cancel) { renaming = nil }
        }
    }

    private var deleteTitle: String {
        pendingDelete.count == 1 ? "Usunąć trwale „\(pendingDelete[0].name)”?" : "Usunąć trwale \(pendingDelete.count) elementów?"
    }

    private func beginRename(_ entry: EntryDTO) {
        newName = entry.name
        renaming = entry
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Wgraj"
        if panel.runModal() == .OK { let urls = panel.urls; Task { await state.upload(urls) } }
    }

    private func saveToMac(_ items: [EntryDTO]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Zapisz tutaj"
        panel.message = "Wybierz folder na Macu"
        if panel.runModal() == .OK, let dir = panel.url { Task { await state.download(items, to: dir) } }
    }

    /// Lets a row be dragged to Finder: the item is copied off the device when dropped.
    private func provider(for entry: EntryDTO) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = entry.name
        let type: UTType = entry.isDirectory ? .folder : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            Task { @MainActor in
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfsm-drag-" + UUID().uuidString)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                await state.download([entry], to: dir)
                let url = dir.appendingPathComponent(entry.name)
                progress.completedUnitCount = 1
                if FileManager.default.fileExists(atPath: url.path) {
                    completion(url, false, nil)
                } else {
                    completion(nil, false, CocoaError(.fileReadUnknown))
                }
            }
            return progress
        }
        return provider
    }
}


/// A failed action, and what the user can do about it.
private struct ErrorCard: View {
    let message: String
    let needsRepair: Bool
    let busy: Bool
    let repair: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 30)).foregroundStyle(.orange)
            Text(message).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if needsRepair {
                Button("Napraw i otwórz", action: repair).buttonStyle(.borderedProminent).disabled(busy)
            } else {
                Button("OK", action: dismiss)
            }
        }
        .padding(20)
        .frame(maxWidth: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding()
    }
}
