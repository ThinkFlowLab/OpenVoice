import Testing
@testable import OpenVoice

@Suite struct OnboardingTests {
    @Test func closingTheWindowEndsOnboarding() {
        #expect(OnboardingRules.closingCompletesOnboarding(isTerminating: false))
    }

    /// #247: after Reopen OpenVoice, or macOS's "Quit & Reopen", the
    /// walkthrough never came back.
    @Test func quittingDoesntEndOnboarding() {
        #expect(!OnboardingRules.closingCompletesOnboarding(isTerminating: true))
    }
}
