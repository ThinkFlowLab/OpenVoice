import Testing
@testable import OpenVoice

struct FinishWaitTests {
    /// Summary transcribes and summarizes the whole recording only after stop, so its wait grows with it.
    @Test func summaryWaitsLongerForALongerRecording() {
        #expect(DictationController.finishWait(for: .summarize, recorded: .seconds(8 * 60)) == .seconds(30 + 120))
        #expect(DictationController.finishWait(for: .summarize, recorded: .seconds(595)) > .seconds(178))
        #expect(DictationController.finishWait(for: .transcribe, recorded: .seconds(8 * 60)) == .seconds(30))
    }
}

struct AutoStopCountdownTests {
    /// The card counts down the last 3 seconds of the silence timeout.
    @Test func theLastThreeSecondsAreCountedDown() {
        let (quiet, steps) = DictationController.countdown(for: .seconds(30))
        #expect(quiet == .seconds(27))
        #expect(steps == [3, 2, 1])
    }

    /// A timeout under 3 seconds is counted down whole.
    @Test func aShortTimeoutIsCountedDownWhole() {
        let (quiet, steps) = DictationController.countdown(for: .seconds(2))
        #expect(quiet == .zero)
        #expect(steps == [2, 1])
    }
}
