import Testing
@testable import OpenVoice

struct HotkeyMonitorTests {
    @Test func onlyAShortPressWithNothingElseIsATap() {
        // Pressed for 0.2 s; the last other key went down 5 s ago: a tap.
        #expect(HotkeyMonitor.isTap(heldFor: 0.2, sinceOtherInput: 5))
        // ⌘C: C went down 0.1 s ago, while ⌘ was held for 0.2 s.
        #expect(!HotkeyMonitor.isTap(heldFor: 0.2, sinceOtherInput: 0.1))
        // Held too long.
        #expect(!HotkeyMonitor.isTap(heldFor: 0.8, sinceOtherInput: 5))
    }
}
