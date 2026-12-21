import Foundation
@testable import HelperDaemon
import Testing
import TestSupport

@Suite struct MountGuardTests {
    /// A pulled-out stick's disk number is soon given to the next one plugged in; that one
    /// must mount normally.
    @Test func holdEndsWhenDiskDisappears() throws {
        let mountGuard = try #require(MountGuard())
        let disk = try TestImage.attachRaw(try TestImage.make())
        let token = mountGuard.hold(disk)
        #expect(mountGuard.isHeld(disk))
        TestImage.detach(disk)
        let deadline = Date().addingTimeInterval(5)
        while mountGuard.isHeld(disk) && Date() < deadline { usleep(50_000) }
        #expect(!mountGuard.isHeld(disk))
        // A late release of the old hold must not cancel a newer one on the same name.
        let newer = mountGuard.hold(disk)
        mountGuard.release(token)
        #expect(mountGuard.isHeld(disk))
        mountGuard.release(newer)
        #expect(!mountGuard.isHeld(disk))
    }

    /// Disk events still queued for a guard that has just been released must not crash.
    @Test func releasedGuardIgnoresLateEvents() throws {
        let image = try TestImage.make()
        for _ in 0..<5 {
            var guards = (0..<20).compactMap { _ in MountGuard() }
            let disk = try TestImage.attachRaw(image)
            TestImage.detach(disk)
            guards.removeAll()
            usleep(200_000)
        }
    }

    @Test func bsdNames() {
        #expect(MountGuard.bsdName(of: "/dev/disk4s1") == "disk4s1")
        #expect(MountGuard.bsdName(of: "/dev/rdisk4s1") == "disk4s1")
        #expect(MountGuard.bsdName(of: "/tmp/x.img") == nil)
    }
}
