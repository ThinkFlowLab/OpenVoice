import Foundation
import Testing
@testable import OpenVoice

@MainActor
struct VocabularyTests {
    /// The host counts a term's length in code points: a decomposed é is
    /// one Character but two code points.
    @Test func lengthIsCountedAsTheHostCountsIt() {
        let vocabulary = Vocabulary.shared
        let decomposed = String(repeating: "e\u{301}", count: 60)
        #expect(decomposed.count == 60)
        #expect(!vocabulary.canAdd(decomposed))
        #expect(vocabulary.problem(decomposed) != nil)
        #expect(vocabulary.canAdd(String(repeating: "é", count: 100)))  // precomposed: 100 code points
        #expect(!vocabulary.canAdd("   "))
    }
}
