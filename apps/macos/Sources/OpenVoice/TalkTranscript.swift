import Foundation

/// What the host reports in a talk (`talk: true` on /v1/listen; docs/reference.md,
/// Talking). `n` is the utterance's number: an answer carries its question's.
enum TalkEvent: Sendable, Equatable {
    case speechStart(Int)
    case partial(Int, String)
    case speechEnd(Int)
    case speechDropped(Int)
    /// What was heard. It comes again, with more words, when the user went on
    /// after a pause. `answered`: a yes or no to a question.
    case heard(Int, String, answered: Bool)
    /// The voice starts on these words; `aside`: no part of the answer ("One moment.").
    case say(Int, String, aside: Bool)
    case interrupted
    /// `details`: what the action is given.
    case confirm(Int, id: String, name: String, details: String)
    case tool(Int, name: String, details: String)
    case toolDone(name: String, ok: Bool)
    /// The answer's whole text; its voice can still be playing.
    case answered(Int, question: String, answer: String, notes: [String])
    /// This turn failed; the talk goes on.
    case failed(Int, String)

    init?(_ object: [String: Any]) {
        let n = object["utterance"] as? Int ?? 0, text = object["text"] as? String ?? "", name = object["name"] as? String ?? ""
        switch object["type"] as? String {
        case "speech_start": self = .speechStart(n)
        case "partial": self = .partial(n, text)
        case "speech_end": self = .speechEnd(n)
        case "speech_dropped": self = .speechDropped(n)
        case "transcript": self = .heard(n, object["raw"] as? String ?? "", answered: object["answer"] != nil)
        case "say": self = .say(n, text, aside: object["aside"] as? Bool == true)
        case "interrupted": self = .interrupted
        case "confirm":
            guard let id = object["id"] as? String else { return nil }
            self = .confirm(n, id: id, name: name, details: HostListenSession.argumentsText(object))
        case "tool":
            self = .tool(n, name: name, details: HostListenSession.argumentsText(object))
        case "tool_done": self = .toolDone(name: name, ok: object["ok"] as? Bool == true)
        case "final":
            let result = object["result"] as? [String: Any]
            self = .answered(n, question: result?["raw"] as? String ?? "", answer: result?["text"] as? String ?? "",
                             notes: result?["notes"] as? [String] ?? [])
        // Without an utterance the whole session failed, which HostListenSession reports.
        case "error" where object["utterance"] is Int:
            self = .failed(n, (object["error"] as? [String: Any])?["message"] as? String ?? "The host reported an error.")
        default: return nil
        }
    }
}

/// The conversation as the talk window shows it: what the user said, what the
/// voice says as it says it, and the actions it took.
struct TalkTranscript: Equatable {
    /// How an action the user approved went. `unknown`: the talk ended before its tool reported back, so it may
    /// have worked; shown as failed, the user would do it again.
    enum Outcome { case running, done, failed, unknown }
    struct Line: Identifiable, Equatable {
        enum Kind: Equatable {
            case you, agent, note, problem
            case action(Outcome)
        }
        let id: Int
        /// Which part of the talk it is: "you-3", "agent-3-0", or a tool's name.
        let key: String
        var kind: Kind
        var text: String
        var detail = ""
        /// Still being heard.
        var live = false
        /// The user talked over it.
        var cut = false
    }
    enum Mode { case ready, listening, fast, deep }

    private(set) var lines: [Line] = []
    /// The action waiting for a yes or no, and the turn that asks.
    struct Question: Equatable {
        let id: String, turn: Int
        /// The action and what it is given, to read before answering: the voice may not have got there yet.
        let action: String, details: String
    }
    private(set) var question: Question?
    /// What it is doing, in a few words, under the mode.
    private(set) var step = ""
    private(set) var hearing = false
    private var tool = false
    private var nextID = 0
    /// After a question was answered, what the voice says next in that turn is a new paragraph.
    private var part: [Int: Int] = [:]
    /// Names of the actions asked about, so their run shows as a card; a lookup only shows as the step.
    private var asked: Set<String> = []
    private static let most = 40

    func mode(speaking: Bool) -> Mode { hearing ? .listening : tool ? .deep : speaking ? .fast : .ready }

    @MainActor mutating func apply(_ event: TalkEvent) {
        switch event {
        case .speechStart(let n):
            hearing = true
            line(mine(n), .you) { $0.live = true }
        case .partial(let n, let text):
            hearing = true  // words that cut the voice off come without a speechStart
            line(mine(n), .you) { $0.live = true; $0.text = text }
        case .speechEnd:
            hearing = false
        case .speechDropped(let n):
            hearing = false
            let key = mine(n)
            lines.removeAll { $0.key == key && $0.live }
        case .heard(let n, let text, let answered):
            hearing = false
            let key = mine(n)
            lines.removeAll { $0.live && $0.key != key }  // half heard, said again in this one
            if answered {
                part[n, default: 0] += 1
            } else if question == nil, part[n] == nil {
                lines.removeAll { $0.key == "agent-\(n)-0" }  // said more: a new answer follows
            }
            line(key, .you) { $0.live = false; $0.text = text }
            question = nil  // answered, or something else was said and the host dropped it
        case .say(let n, let text, let aside):
            guard !aside else { step = text.trimmingCharacters(in: CharacterSet(charactersIn: ".。")); break }
            line("agent-\(n)-\(part[n] ?? 0)", .agent) { $0.text += ($0.text.isEmpty ? "" : " ") + text }
        case .interrupted:
            hearing = true
            // The event carries the new turn's number: what was cut is the last thing the voice was saying.
            if let last = lines.lastIndex(where: { $0.kind == .agent }) { lines[last].cut = true }
        case .confirm(let n, let id, let name, let details):
            asked.insert(name)
            question = Question(id: id, turn: n, action: Self.title(name), details: details)
        case .tool(_, let name, let details):
            question = nil
            tool = true
            step = Self.doing(name)
            if asked.remove(name) != nil {
                add(name, .action(.running), Self.title(name), detail: details)
            }
        case .toolDone(let name, let ok):
            tool = false
            step = ""
            if let running = lines.lastIndex(where: { $0.key == name && $0.kind == .action(.running) }) {
                lines[running].kind = .action(ok ? .done : .failed)
            }
        case .answered(_, _, _, let notes):
            tool = false
            step = ""
            question = nil  // nobody answered it in time: the host has declined it
            if !notes.isEmpty {
                add("notes", .note, tr("From your notes: ", "来自你的笔记：")
                    + notes.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
            }
        case .failed(let n, let message):
            lines.removeAll { $0.live && $0.key.hasPrefix("you-\(n)") && ($0.key.dropFirst("you-\(n)".count).first ?? "-") == "-" }
            if question?.turn == n { question = nil }
            tool = false
            step = ""
            add("problem", .problem, message)
        }
    }

    /// The user clicked an answer to `question`.
    mutating func settled() {
        if let question { part[question.turn, default: 0] += 1 }
        question = nil
    }

    /// The talk is over: nothing is being heard, asked or done any more.
    mutating func ended(problem: String? = nil) {
        lines.removeAll { $0.live }
        (hearing, tool, step, question, asked, part) = (false, false, "", nil, [], [:])
        // The next talk counts its utterances from 1 again.
        lines = lines.map { Line(id: $0.id, key: "", kind: $0.kind == .action(.running) ? .action(.unknown) : $0.kind,
                                 text: $0.text, detail: $0.detail, cut: $0.cut) }
        if let problem { add("", .problem, problem) }
    }

    /// Where the user's words go: while a question waits, its answer is a paragraph of its own in the same turn.
    private func mine(_ n: Int) -> String { "you-\(n)" + (question.map { "-" + $0.id } ?? "") }

    private mutating func line(_ key: String, _ kind: Line.Kind, _ change: (inout Line) -> Void) {
        if !lines.contains(where: { $0.key == key }) { add(key, kind, "") }
        if let index = lines.lastIndex(where: { $0.key == key }) { change(&lines[index]) }
    }

    private mutating func add(_ key: String, _ kind: Line.Kind, _ text: String, detail: String = "") {
        lines.append(Line(id: nextID, key: key, kind: kind, text: text, detail: detail))
        nextID += 1
        if lines.count > Self.most { lines.removeFirst(lines.count - Self.most) }
    }

    /// "reminders__create_reminder" or "create_reminder" as "Create reminder".
    static func title(_ tool: String) -> String {
        let words = (tool.components(separatedBy: "__").last ?? tool).replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    @MainActor private static func doing(_ tool: String) -> String {
        switch tool {
        case "web_search": tr("Searching the web", "正在搜索网页")
        case "get_weather": tr("Checking the weather", "正在查询天气")
        default: title(tool)
        }
    }
}

/// The exchanges a later talk may build on: answers the user heard to the end. The host keeps an interrupted answer only
/// as far as it was heard; here the rest of it would come back as if it had been said, so such an answer is left out.
struct TalkMemory {
    private(set) var exchanges: [AgentTurn] = []
    /// The latest answer: it comes again when the user went on after a pause.
    private var latest: (n: Int, turn: AgentTurn, cut: Bool)?
    /// What the voice has begun to say, by turn.
    private var said: [Int: String] = [:]

    /// `playing`: voice is still waiting to be played. Returns an exchange that is over, for History.
    mutating func apply(_ event: TalkEvent, playing: Bool) -> AgentTurn? {
        switch event {
        case .speechStart(let n) where n != latest?.n:
            return settle(playing: playing)
        case .heard(let n, _, let answered):
            defer { if !answered { said[n] = nil } }  // said more: a new answer follows
            return n != latest?.n ? settle(playing: playing) : nil
        case .say(let n, let text, aside: false):
            said[n, default: ""] += text
        case .interrupted:
            latest?.cut = true
        case .answered(let n, let question, let answer, let notes) where !question.isEmpty:
            let before = n != latest?.n ? settle(playing: playing) : nil
            latest = (n, AgentTurn(question: question, answer: answer, failed: answer.isEmpty, notes: notes), false)
            return before
        default:
            break
        }
        return nil
    }

    /// The latest exchange is over: the next one begins, or the talk ended.
    mutating func settle(playing: Bool) -> AgentTurn? {
        guard let (n, turn, cut) = latest else { return nil }
        latest = nil
        // `final` can come before the voice has got to the end, or to any of it.
        let whole = Self.words(said[n] ?? "").hasSuffix(Self.words(turn.answer))
        if !turn.failed, !cut, !playing, whole { exchanges = (exchanges + [turn]).suffix(10) }
        return turn.failed ? nil : turn
    }

    /// The talk ended; the next one counts its turns from 1 again.
    mutating func end(playing: Bool) -> AgentTurn? {
        defer { said = [:] }
        return settle(playing: playing)
    }

    /// Letters and figures only: the voice leaves out Markdown and emoji.
    private static func words(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}
