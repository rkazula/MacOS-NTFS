import AppCore
import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            snapshotWindows(into: CommandLine.arguments[i + 1])
        }
    }

    /// Development aid: renders the app's own windows to PNG files a few seconds after launch.
    private func snapshotWindows(into directory: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            for (n, window) in NSApp.windows.filter({ $0.isVisible && $0.frame.width > 300 }).enumerated() {
                guard let view = window.contentView?.superview ?? window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("window-\(n).png"))
            }
        }
    }

    // The menu bar item keeps the app alive after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct NTFSManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Local private var state = AppState()

    var body: some Scene {
        Window("NTFS Manager", id: "main") {
            MainWindow()
                .environment(state)
                .frame(minWidth: 760, minHeight: 440)
        }
        .defaultSize(width: 900, height: 560)

        MenuBarExtra("NTFS Manager", systemImage: "externaldrive.fill") {
            MenuBarView().environment(state)
        }
    }
}
