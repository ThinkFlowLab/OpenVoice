import Foundation

/// Your vocabulary: names, jargon and abbreviations that are easy to
/// mis-hear. Each session sends it as `options.dictionary`, and the host
/// tells the speech model to expect these words.
@MainActor
final class Vocabulary: ObservableObject {
    static let shared = Vocabulary()

    /// The host's limits: 500 entries, 100 characters each, counted as the
    /// host counts them (Unicode code points): over it, the host rejects
    /// the whole session.
    static let maxWords = 500
    static let maxLength = 100

    @Published private(set) var words: [String] {
        didSet { UserDefaults.standard.set(words, forKey: "vocabulary") }
    }

    private init() {
        words = UserDefaults.standard.stringArray(forKey: "vocabulary") ?? []
    }

    /// Whether `word`, trimmed, can be added: not empty, and no `problem`.
    func canAdd(_ word: String) -> Bool {
        !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && problem(word) == nil
    }

    /// Why `word` can't be added, if it can't: too long, there already, or
    /// the list is full.
    func problem(_ word: String) -> String? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.unicodeScalars.count > Self.maxLength {
            return tr("Too long: at most \(Self.maxLength) characters.", "太长：最多 \(Self.maxLength) 个字符。")
        }
        if words.contains(word) { return tr("Already in the list.", "已在词库中。") }
        if words.count >= Self.maxWords { return tr("The list is full (\(Self.maxWords) words).", "词库已满（\(Self.maxWords) 个）。") }
        return nil
    }

    func add(_ word: String) {
        guard canAdd(word) else { return }
        words.append(word.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func remove(_ word: String) {
        words.removeAll { $0 == word }
    }
}
