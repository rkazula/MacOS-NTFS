import AppCore
import HelperProtocol
import SwiftUI

/// Confirms and runs formatting of a whole disk.
struct FormatSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let device: Device
    @Local private var label = "PENDRIVE"
    @Local private var understood = false
    @Local private var working = false
    @Local private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sformatuj do NTFS").font(.title2).bold()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text("Urządzenie").foregroundStyle(.secondary); Text(device.name) }
                GridRow { Text("Producent").foregroundStyle(.secondary); Text(device.vendor.isEmpty ? "—" : device.vendor) }
                GridRow { Text("Rozmiar").foregroundStyle(.secondary); Text(formatBytes(device.sizeBytes)) }
                GridRow { Text("System").foregroundStyle(.secondary); Text(device.wholeDisk) }
            }
            TextField("Nazwa nośnika", text: $label).textFieldStyle(.roundedBorder)
            if !WindowsName.isValidLabel(label) {
                Text("Nazwa: 1–32 znaki, bez \\ / : * ? \" < > |").font(.caption).foregroundStyle(.red)
            }
            Label("Cały nośnik zostanie wymazany. Wszystkie dane i partycje na nim przepadną.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Toggle("Rozumiem, że wszystkie dane zostaną usunięte", isOn: $understood)
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small); Text("Formatowanie…") }
                Spacer()
                Button("Anuluj", role: .cancel) { dismiss() }.disabled(working)
                Button("Sformatuj", role: .destructive) {
                    working = true
                    failure = nil
                    Task {
                        failure = await state.format(device, label: label)
                        working = false
                        if failure == nil { dismiss() }
                    }
                }
                .disabled(!understood || working || !WindowsName.isValidLabel(label))
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
