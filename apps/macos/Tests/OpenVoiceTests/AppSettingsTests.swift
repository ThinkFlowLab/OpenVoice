import Testing
@testable import OpenVoice

struct AppSettingsTests {
    /// A Transcribe key saved as Left Command before Translate existed must
    /// not leave Translate's default on the same key.
    @Test func collidingHotkeyGetsTheFirstFreeKey() {
        #expect(AppSettings.free(.leftCommand, taken: [.leftOption]) == .leftCommand)
        #expect(AppSettings.free(.leftCommand, taken: [.leftCommand]) == .leftOption)
        #expect(AppSettings.free(.leftOption, taken: [.leftOption, .leftCommand]) == .leftControl)
    }
}
