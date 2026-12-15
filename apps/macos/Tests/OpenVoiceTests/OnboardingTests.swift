import Testing
@testable import OpenVoice

@Suite struct OnboardingTests {
    @Test func closingTheWindowEndsOnboarding() {
        #expect(OnboardingRules.closingCompletesOnboarding(isReopening: false))
    }

    /// #247: after Reopen OpenVoice, Get started never appeared.
    @Test func reopeningForInputMonitoringDoesntEndOnboarding() {
        #expect(!OnboardingRules.closingCompletesOnboarding(isReopening: true))
    }
}
