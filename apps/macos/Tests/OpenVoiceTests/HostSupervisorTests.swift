import Foundation
import Testing
@testable import OpenVoice

struct HostSupervisorTests {
    @Test func onlyTheBundledPythonIsTakenForALeftover() {
        #expect(HostSupervisor.isBundledPython("/Applications/OpenVoice.app/Contents/Resources/host/python/bin/python3.12"))
        #expect(!HostSupervisor.isBundledPython("/Users/me/OpenVoice/.venv/bin/python3"))
    }
}
