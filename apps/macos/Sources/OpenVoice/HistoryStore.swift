import Foundation

/// One past dictation result. Persisted (not just kept in memory) so the
/// History tab has something to show after an app restart.
struct TranscriptEntry: Identifiable, Codable {
    let id: UUID
    let date: Date
    let mode: DictationMode
    let text: String
    let translatedText: String?
    /// Who said it, from the local host's opt-in speaker labels — nil
    /// unless AppSettings.enableSpeakerLabels is on (and that host
    /// feature is itself available). Advisory only; never used to
    /// authorize anything.
    let speakerLabel: String?

    init(mode: DictationMode, text: String, translatedText: String?, speakerLabel: String? = nil) {
        self.id = UUID()
        self.date = Date()
        self.mode = mode
        self.text = text
        self.translatedText = translatedText
        self.speakerLabel = speakerLabel
    }
}

/// Backs both the menu bar's "Recent" list (first few entries) and the
/// full History tab. Capped so the file on disk can't grow without bound.
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var entries: [TranscriptEntry] = []

    private let maxEntries = 200
    private let fileURL: URL

    private init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenVoice", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    func add(mode: DictationMode, text: String, translatedText: String?, speakerLabel: String? = nil) {
        entries.insert(TranscriptEntry(mode: mode, text: text, translatedText: translatedText, speakerLabel: speakerLabel), at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        entries = (try? JSONDecoder().decode([TranscriptEntry].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
