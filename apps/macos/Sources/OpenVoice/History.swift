import AppKit

/// Where an entry came from: the session, and the app its text went to.
/// Taken when a session starts (DictationController).
struct HistorySource {
    let session: UUID
    let app: String?
    let appID: String?

    /// A new session, going to the app in front (not OpenVoice itself).
    @MainActor static func current() -> HistorySource {
        let front = NSWorkspace.shared.frontmostApplication
        let other = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front
        return HistorySource(session: UUID(), app: other?.localizedName, appID: other?.bundleIdentifier)
    }
}

struct HistoryEntry: Identifiable, Codable {
    let id: UUID
    let date: Date
    /// What was heard.
    let text: String
    /// Nil in entries saved before there was more than one mode.
    var mode: DictationMode?
    /// Translate's translation, which is what was pasted.
    var translation: String?
    /// Agent's answer to `text`.
    var answer: String?
    /// Summary's summary of `text`, which is what was pasted.
    var summary: String?
    /// What was heard before clean-up, when it differs from `text`.
    var raw: String?
    /// The session the entry came from: a dictation's sentences share it.
    var session: UUID?
    /// The app the text went to, by name and bundle id.
    var app: String?
    var appID: String?
    /// Pinned: kept by Keep for, Delete older than and the 2000 limit;
    /// only deleting it, or Clear, removes it.
    var pinned: Bool?

    /// What came of `text`, shown under it and copied: the translation,
    /// the answer or the summary.
    var output: String? { translation ?? answer ?? summary }
}

/// Every pasted sentence and Agent exchange, newest first, when
/// AppSettings.keepHistory is on: kept on this Mac only, in
/// ~/Library/Application Support/OpenVoice/history.json: for as many days as
/// AppSettings.historyKeepDays says (until deleted by default), and at most the latest 2000 unpinned. The file is left out of Time Machine
/// backups, so Clear leaves no copy behind.
@MainActor
final class History: ObservableObject {
    static let shared = History()
    /// A safety limit on unpinned entries, so the file (rewritten on every
    /// add) stays near 1 MB. Pinned entries aren't counted: the file grows
    /// past it only by what the user chose to pin.
    nonisolated static let maxEntries = 2000
    /// The choices for how long entries are kept, in days; 0 is until deleted.
    nonisolated static let keepDayChoices = [1, 7, 30, 0]

    @Published private(set) var entries: [HistoryEntry] = []
    /// The size of history.json, for the line under the list.
    @Published private(set) var fileSize = 0
    private let settings: AppSettings
    private let fileURL: URL
    /// Where an unreadable history.json is set aside.
    private let asideURL: URL

    /// `directory`: where history.json is kept; tests use a folder of their own.
    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("OpenVoice", isDirectory: true),
         settings: AppSettings = .shared) {
        self.settings = settings
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        asideURL = dir.appendingPathComponent("history.unreadable.json")
        // Off: nothing is kept, including what an earlier run kept.
        guard settings.keepHistory else {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: asideURL)
            return
        }
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            self.entries = entries
            prune()
        } else {
            // Unreadable (damaged, or from a newer version): set it aside
            // rather than overwrite it with the next entry.
            try? FileManager.default.removeItem(at: asideURL)
            try? FileManager.default.moveItem(at: fileURL, to: asideURL)
        }
        fileSize = Self.size(of: fileURL)
    }

    /// `raw`: what was heard before clean-up, kept only when it differs.
    /// `source`: the session and app, when the entry comes from a session.
    func add(_ text: String, mode: DictationMode, translation: String? = nil, answer: String? = nil, summary: String? = nil,
             raw: String? = nil, source: HistorySource? = nil) {
        guard settings.keepHistory else { return }
        entries.insert(HistoryEntry(id: UUID(), date: .now, text: text, mode: mode, translation: translation, answer: answer,
                                    summary: summary, raw: Self.original(raw, of: text), session: source?.session,
                                    app: source?.app, appID: source?.appID), at: 0)
        entries = Self.pruned(entries, keepDays: settings.historyKeepDays)
        save()
    }

    /// Removes what is older than History keeps (AppSettings.historyKeepDays):
    /// at launch, on each add, when the setting changes and when History is
    /// opened, so an app left running all week still lets old entries go.
    func prune() {
        let kept = Self.pruned(entries, keepDays: settings.historyKeepDays)
        guard kept.count != entries.count else { return }
        entries = kept
        save()
    }

    /// `entries` without those older than `keepDays` days (none for 0), and
    /// at most the newest `max`; pinned entries are always kept.
    nonisolated static func pruned(_ entries: [HistoryEntry], keepDays: Int, max: Int = maxEntries,
                                   now: Date = .now) -> [HistoryEntry] {
        var kept = entries
        if keepDays > 0 {
            let oldest = now.addingTimeInterval(-Double(keepDays) * 86_400)
            kept.removeAll { $0.date < oldest && $0.pinned != true }
        }
        // The limit counts only what isn't pinned.
        var unpinned = 0
        return kept.filter { entry in
            guard entry.pinned != true else { return true }
            unpinned += 1
            return unpinned <= max
        }
    }

    /// A "Keep for" choice's name.
    static func keepForLabel(_ days: Int) -> String {
        switch days {
        case 0: tr("Forever", "永久")
        case 1: tr("1 day", "1 天")
        default: tr("\(days) days", "\(days) 天")
        }
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    /// The entries whose text, output, words before clean-up or app contains
    /// `query`, in any case and with or without accents; all of them for an
    /// empty query.
    nonisolated static func matching(_ entries: [HistoryEntry], _ query: String) -> [HistoryEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        let has = { (text: String) in text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        return entries.filter { has($0.text) || has($0.output ?? "") || has($0.raw ?? "") || has($0.app ?? "") }
    }

    /// The entries of one mode and one app; nil means any. An entry from
    /// before modes were kept counts as Transcribe.
    nonisolated static func filtered(_ entries: [HistoryEntry], mode: DictationMode?, app: String?) -> [HistoryEntry] {
        entries.filter { entry in
            (mode == nil || (entry.mode ?? .transcribe) == mode) && (app == nil || entry.app == app)
        }
    }

    /// The apps entries went to, by name, for the app filter.
    nonisolated static func apps(in entries: [HistoryEntry]) -> [String] {
        Set(entries.compactMap(\.app)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// `entries`, newest first, in one group per calendar day: the newest
    /// day first, each day's entries in the order they came.
    nonisolated static func byDay(_ entries: [HistoryEntry],
                                  calendar: Calendar = .current) -> [(day: Date, entries: [HistoryEntry])] {
        var days: [(day: Date, entries: [HistoryEntry])] = []
        var index: [Date: Int] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if let i = index[day] {
                days[i].entries.append(entry)
            } else {
                index[day] = days.count
                days.append((day, [entry]))
            }
        }
        return days.sorted { $0.day > $1.day }
    }

    /// The Mac's locale in the app's language (AppSettings.appLanguage),
    /// for History's dates and times: words follow the app, while date
    /// order and the 12- or 24-hour clock stay the Mac's.
    static var locale: Locale { locale(AppSettings.shared.appLanguage) }

    /// `base` with only its language set to `language`: region and hour
    /// cycle are kept.
    nonisolated static func locale(_ language: AppLanguage, keeping base: Locale = .current) -> Locale {
        var components = Locale.Components(locale: base)
        var languageComponents = Locale.Language.Components(identifier: language == .chinese ? "zh-Hans" : "en")
        languageComponents.region = base.region
        components.languageComponents = languageComponents
        components.region = base.region
        components.hourCycle = base.hourCycle
        return Locale(components: components)
    }

    /// `entries`, newest first, with each session's sentences together:
    /// one group per session, in the order the sessions came, and each
    /// group's sentences in the order they were said. An entry without a
    /// session (from before sessions were kept, or a retried sentence) is
    /// a group of its own.
    nonisolated static func bySession(_ entries: [HistoryEntry]) -> [[HistoryEntry]] {
        var groups: [[HistoryEntry]] = []
        var index: [UUID: Int] = [:]
        for entry in entries {
            if let session = entry.session, let i = index[session] {
                groups[i].append(entry)
            } else {
                if let session = entry.session { index[session] = groups.count }
                groups.append([entry])
            }
        }
        return groups.map { $0.reversed() }
    }

    /// A session's sentences as one text, joined the way dictation joins
    /// them (a space, but none next to Chinese or Japanese).
    nonisolated static func joined(_ texts: [String]) -> String {
        texts.reduce("") { DictationController.joined($0, $1) }
    }

    /// What copying a session card gives: the sentences joined, or their
    /// translations or summaries when every sentence has one; for Agent,
    /// each question with its answer, a blank line between exchanges.
    nonisolated static func copyText(_ entries: [HistoryEntry]) -> String {
        if entries.first?.mode == .respond {
            return entries.map { [$0.text, $0.answer].compactMap { $0 }.joined(separator: "\n") }
                .joined(separator: "\n\n")
        }
        let outputs = entries.compactMap(\.output)
        return joined(outputs.count == entries.count ? outputs : entries.map(\.text))
    }

    /// A day's header: Today, Yesterday, else the weekday and date, with
    /// the year only when it isn't this year, in the app's language.
    static func dayTitle(_ day: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return tr("Today", "今天") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return tr("Yesterday", "昨天")
        }
        var style = Date.FormatStyle(date: .omitted, time: .omitted).weekday(.abbreviated).day().month(.abbreviated)
        style.timeZone = calendar.timeZone
        style = style.locale(locale)
        if calendar.component(.year, from: day) != calendar.component(.year, from: now) { style = style.year() }
        return day.formatted(style)
    }

    /// `raw` when clean-up changed it: nil when it is blank or the same as
    /// `text`, so an entry stores the words twice only when they differ.
    nonisolated static func original(_ raw: String?, of text: String) -> String? {
        let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty || raw == text.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : raw
    }

    /// Deletes everything, the set-aside unreadable file too, so nothing
    /// kept is left behind.
    func clear() {
        entries = []
        save()
        try? FileManager.default.removeItem(at: asideURL)
    }

    /// A card's entries and every other entry of their sessions: a session
    /// card shows only the sentences of one day that search lets through,
    /// but pinning it pins the whole session.
    nonisolated static func wholeSessions(_ shown: [HistoryEntry], in all: [HistoryEntry]) -> [UUID] {
        let sessions = Set(shown.compactMap(\.session))
        let ids = Set(shown.map(\.id))
        return all.filter { ids.contains($0.id) || $0.session.map(sessions.contains) == true }.map(\.id)
    }

    /// Pins the entries, or unpins them when they all are pinned.
    func togglePin(_ ids: [UUID]) {
        let ids = Set(ids)
        let pin = !entries.filter { ids.contains($0.id) }.allSatisfy { $0.pinned == true }
        for i in entries.indices where ids.contains(entries[i].id) {
            entries[i].pinned = pin ? true : nil
        }
        save()
    }

    /// The entries as Markdown, for Export: a heading per day, then each
    /// session (or entry) with its time, mode and app, what was said, and
    /// what came of it.
    static func markdown(_ entries: [HistoryEntry], now: Date = .now, calendar: Calendar = .current) -> String {
        var lines = ["# " + tr("OpenVoice history", "OpenVoice 历史记录")]
        for day in byDay(entries, calendar: calendar) {
            lines += ["", "## " + dayTitle(day.day, now: now, calendar: calendar)]
            for session in bySession(day.entries) {
                let first = session[0]
                var style = Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
                style.timeZone = calendar.timeZone
                var heading = first.date.formatted(style) + " · " + (first.mode ?? .transcribe).label
                if let app = first.app { heading += " → " + app }
                lines += ["", "**\(heading)**", ""]
                if first.mode == .respond {
                    for entry in session {
                        lines.append("> " + entry.text)
                        if let answer = entry.output { lines += ["", answer, ""] }
                    }
                } else {
                    lines.append(joined(session.map(\.text)))
                    let outputs = session.compactMap(\.output)
                    if outputs.count == session.count { lines += ["", "→ " + joined(outputs)] }
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Deletes the given entries: the sentences a session card shows, and
    /// only those (not the ones search hides, or the part of the session
    /// shown under the other day).
    func remove(_ ids: [UUID]) {
        let ids = Set(ids)
        entries.removeAll { ids.contains($0.id) }
        save()
    }

    /// Deletes the entries older than `days` days, whatever Keep for says.
    func deleteOlder(than days: Int) {
        let kept = Self.pruned(entries, keepDays: days, max: .max)
        guard kept.count != entries.count else { return }
        entries = kept
        save()
    }

    /// The line under the list: how many entries, the file's size, and
    /// since when, e.g. "312 entries · 84 KB · since 2 Dec".
    static func storageLine(count: Int, bytes: Int, oldest: Date?, now: Date = .now,
                            calendar: Calendar = .current) -> String {
        let size = Int64(bytes).formatted(.byteCount(style: .file).locale(locale))
        var parts = [count == 1 ? tr("1 entry", "1 条记录") : tr("\(count) entries", "\(count) 条记录"), size]
        if let oldest {
            // The year too when it isn't this year: "since 9 Nov" would read as this November.
            var style = Date.FormatStyle(date: .omitted, time: .omitted).day().month(.abbreviated)
            style.timeZone = calendar.timeZone
            style = style.locale(locale)
            if calendar.component(.year, from: oldest) != calendar.component(.year, from: now) { style = style.year() }
            parts.append(tr("since ", "始于 ") + oldest.formatted(style))
        }
        return parts.joined(separator: " · ")
    }

    private static func size(of url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
        // Again after every write: an atomic write replaces the file.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = fileURL
        try? url.setResourceValues(values)
        fileSize = Self.size(of: fileURL)
    }
}
