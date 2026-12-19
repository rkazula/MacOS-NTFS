import HelperDaemon
import Testing

@Suite struct DevicePolicyTests {
    private func facts(internal i: Bool = false, virtual v: Bool = false, boot b: Bool = false) -> DiskFacts {
        DiskFacts(isInternal: i, isWhole: false, isVirtual: v, isBootOrSystem: b)
    }

    @Test func externalDiskIsAllowedEvenIfNotRemovable() { #expect(isAllowed(facts())) }
    @Test func internalDiskIsRefused() { #expect(!isAllowed(facts(internal: true))) }
    @Test func diskImageIsRefused() { #expect(!isAllowed(facts(virtual: true))) }
    @Test func bootDiskIsRefused() { #expect(!isAllowed(facts(boot: true))) }

    @Test(arguments: ["disk0", "disk0s1", "disk1s1", "../disk4", "disk4s1/x", "", "rdisk4", "disk4 ", "/dev/disk4"])
    func realPolicyRefusesInternalAndMalformed(_ name: String) {
        #expect(ExternalDiskPolicy().resolve(name) == nil)
    }

    @Test func wholeDiskNames() {
        #expect(wholeDisk(of: "disk4s1") == "disk4")
        #expect(wholeDisk(of: "disk12s3") == "disk12")
        #expect(wholeDisk(of: "disk4") == "disk4")
    }
}
