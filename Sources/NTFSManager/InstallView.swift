import AppCore
import SwiftUI

/// Shown until the privileged helper is installed and matches this app.
struct InstallView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield").font(.system(size: 46)).foregroundStyle(.secondary)
            Text(state.helperState == .versionMismatch ? "Pomocnik wymaga aktualizacji" : "Zainstaluj pomocnika")
                .font(.title2).bold()
            Text("macOS pozwala zapisywać bezpośrednio na pendrive tylko programom z uprawnieniami administratora. "
                + "NTFS Manager instaluje do tego mały pomocnik systemowy. Hasło podajesz raz — potem formatowanie, "
                + "kopiowanie i usuwanie działają bez pytania. Pomocnik obsługuje wyłącznie nośniki zewnętrzne.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
            Button(state.helperState == .versionMismatch ? "Zaktualizuj pomocnika" : "Zainstaluj pomocnika") {
                Task { await state.installHelper() }
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(state.isInstalling)
            if state.isInstalling { ProgressView().controlSize(.small) }
        }
        .padding(30)
    }
}
