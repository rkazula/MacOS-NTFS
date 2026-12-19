import Testing
@testable import HelperProtocol

@Test func socketPathIsFixed() {
    #expect(helperSocketPath == "/var/run/ntfsmanager.sock")
}
