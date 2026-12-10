import Foundation
import Testing
@testable import OpenVoice

struct HistoryTests {
    private func entry(_ text: String, translation: String? = nil) -> HistoryEntry {
        HistoryEntry(id: UUID(), date: .now, text: text, mode: .translate, translation: translation)
    }

    /// Search finds a word in what was said or in what came of it, in any
    /// case and with or without accents; an empty search shows everything.
    @Test func searchLooksAtWhatWasSaidAndWhatWasPasted() {
        let entries = [entry("See you at three", translation: "À tout à l'heure"), entry("Ship the release")]
        #expect(History.matching(entries, "ship").map(\.text) == ["Ship the release"])
        #expect(History.matching(entries, "a TOUT").map(\.text) == ["See you at three"])
        #expect(History.matching(entries, "  ").count == 2)
        #expect(History.matching(entries, "nothing").isEmpty)
    }
}
