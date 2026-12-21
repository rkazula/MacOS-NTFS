import Foundation
import NTFSCore

/// Keeps one volume open across a burst of operations and closes it (flushing
/// everything to the device) once idle, so the media is consistent between bursts.
final class VolumeSession: @unchecked Sendable {
    let device: String
    private let queue: DispatchQueue
    private let disks: DiskTool
    private let idleClose: TimeInterval
    private var volume: Volume?
    private var openPath: String?
    private var idleTimer: DispatchWorkItem?

    init(device: String, disks: DiskTool, idleClose: TimeInterval) {
        self.device = device
        self.disks = disks
        self.idleClose = idleClose
        queue = DispatchQueue(label: "ntfsmanager.session.\(device)")
    }

    /// Runs `body` with the volume open, serialised with every other use of this device.
    func perform(path: String, _ body: @escaping (Volume) throws -> Void, completion: @escaping (Error?) -> Void) {
        queue.async {
            self.idleTimer?.cancel()
            var failure: Error?
            do {
                if self.volume != nil, self.openPath != path { self.closeNow() }
                // The media may have been pulled out and plugged back in while idle.
                if let v = self.volume, !v.isReachable() { self.closeNow() }
                if self.volume == nil {
                    try self.disks.unmount(self.device)
                    self.volume = try Volume(device: path)
                    self.openPath = path
                }
                try body(self.volume!)
            } catch {
                failure = error
                // After an I/O failure the in-memory state cannot be trusted; start over next time.
                if let e = error as? VolumeError, e == .io || e == .deviceGone { self.closeNow() }
            }
            self.scheduleIdleClose()
            completion(failure)
        }
    }

    /// Closes the volume and waits until it is flushed.
    func close() {
        queue.sync { self.idleTimer?.cancel(); self.closeNow() }
    }

    /// Runs after any queued work, with the volume closed.
    func whenClosed(_ body: @escaping () -> Void) {
        queue.async { self.idleTimer?.cancel(); self.closeNow(); body() }
    }

    private func closeNow() {
        try? volume?.close()
        volume = nil
        openPath = nil
    }

    private func scheduleIdleClose() {
        guard volume != nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.closeNow() }
        idleTimer = item
        queue.asyncAfter(deadline: .now() + idleClose, execute: item)
    }
}
