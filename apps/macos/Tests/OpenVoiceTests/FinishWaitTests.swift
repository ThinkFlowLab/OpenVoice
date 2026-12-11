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
