import Testing
@testable import OpenVoice

/// #217: Agent waits longer for a pause, and longer before it stops listening.
struct AgentPausesTests {
    @Test func agentWaitsAtLeastOneAndAHalfSecondsForAPause() {
        #expect(DictationController.endSilenceMs(for: .respond, setting: 512) == 1500)
        #expect(DictationController.endSilenceMs(for: .respond, setting: 1800) == 1800)
        #expect(DictationController.endSilenceMs(for: .transcribe, setting: 512) == 512)
        #expect(DictationController.endSilenceMs(for: .translate, setting: 300) == 300)
    }

    @Test func agentStopsAfterThirtySecondsOfSilenceTheOthersAfterEight() {
        #expect(DictationController.silenceTimeout(for: .respond) == .seconds(30))
        #expect(DictationController.silenceTimeout(for: .transcribe) == .seconds(8))
        #expect(DictationController.silenceTimeout(for: .translate) == .seconds(8))
    }

    /// #217 part 2: Agent's 30 s count from the answer, not from the end of the question.
    @Test func agentsClockStartsWhenTheAnswerIsDone() {
        let answering = Duration.seconds(90)
        #expect(DictationController.silenceDelay(after: .speechEnd, mode: .respond) == answering)
        #expect(DictationController.silenceDelay(after: .answerDelta, mode: .respond) == answering)
        #expect(DictationController.silenceDelay(after: .confirmAnswered, mode: .respond) == answering)
        #expect(DictationController.silenceDelay(after: .answerDone, mode: .respond) == .seconds(30))
        #expect(DictationController.silenceDelay(after: .start, mode: .respond) == .seconds(30))
        // The other modes, as before.
        #expect(DictationController.silenceDelay(after: .speechEnd, mode: .transcribe) == .seconds(8))
        #expect(DictationController.silenceDelay(after: .confirmAnswered, mode: .transcribe) == .seconds(8))
        #expect(DictationController.silenceDelay(after: .answerDelta, mode: .transcribe) == nil)
    }
}
