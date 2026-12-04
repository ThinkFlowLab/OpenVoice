import Foundation

/// "个人词库" — custom words (names, jargon, abbreviations) that plain ASR
/// tends to mis-hear. Sent to the host as `options.dictionary` on every
/// listen session (see HostListenSession.init / HostClient's multipart
/// options), the vocabulary-biasing mechanism host/sessions/options.py's
/// `Options.dictionary` exposes.
final class VocabularyStore: ObservableObject {
    static let shared = VocabularyStore()

    @Published var words: [String] {
        didSet { UserDefaults.standard.set(words, forKey: Keys.words) }
    }

    private enum Keys {
        static let words = "OpenVoice.vocabularyWords"
    }

    private init() {
        words = UserDefaults.standard.stringArray(forKey: Keys.words) ?? []
    }

    /// What actually gets sent to the host — nil when the list is empty,
    /// so a user who never touches this tab sends the exact same request
    /// as before this feature existed. Each word becomes a `Term` with no
    /// aliases; host/sessions/options.py caps this at 500 entries, far
    /// more than this tab realistically holds.
    var dictionaryPayload: [[String: Any]]? {
        words.isEmpty ? nil : words.map { ["term": $0, "aliases": [String]()] }
    }

    func add(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !words.contains(trimmed) else { return }
        words.append(trimmed)
    }

    func remove(_ word: String) {
        words.removeAll { $0 == word }
    }
}
