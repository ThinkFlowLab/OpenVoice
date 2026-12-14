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

    /// Off, Accessibility mode changes nothing: 8 s, whatever was picked.
    @Test func silenceTimeoutIsEightSecondsWithoutAccessibilityMode() {
        for option in AutoStop.allCases {
            #expect(AppSettings.silenceTimeout(accessibilityMode: false, autoStop: option) == .seconds(8))
        }
    }

    /// On, the pick applies, and "only when I stop it" sets no timeout.
    @Test func accessibilityModeUsesTheChosenAutoStop() {
        #expect(AppSettings.silenceTimeout(accessibilityMode: true, autoStop: .seconds30) == .seconds(30))
        #expect(AppSettings.silenceTimeout(accessibilityMode: true, autoStop: .seconds60) == .seconds(60))
        #expect(AppSettings.silenceTimeout(accessibilityMode: true, autoStop: .never) == nil)
    }

    /// On, a pause of at least 1.5 s ends a sentence, and up to 4 s can be set.
    @Test func accessibilityModeWaitsLongerForAPause() {
        #expect(AppSettings.endSilence(512, accessibilityMode: true) == 1500)
        #expect(AppSettings.endSilence(3000, accessibilityMode: true) == 3000)
        #expect(AppSettings.endSilence(9000, accessibilityMode: true) == 4000)
        #expect(AppSettings.endSilenceRange(accessibilityMode: true) == 200...4000)
    }

    /// Off, the pause stays in 200–2000 ms, as an older host accepts.
    @Test func withoutAccessibilityModeThePauseStaysUnder2s() {
        #expect(AppSettings.endSilence(512, accessibilityMode: false) == 512)
        #expect(AppSettings.endSilence(3000, accessibilityMode: false) == 2000)
        #expect(AppSettings.endSilence(100, accessibilityMode: false) == 200)
    }
}
