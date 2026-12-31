import AppKit
import Carbon.HIToolbox
import Testing
@testable import OpenVoice

@MainActor
struct DictationSessionTests {
    // Keep the callback after its transport dies, like work already queued for the main actor.
    @MainActor private final class Trace {
        let options: DictationController.SessionOptions
        let receive: DictationController.Receive
        weak var owner: Connection?
        var capturing = false
        var actions: [String] = []

        init(_ options: DictationController.SessionOptions, _ receive: @escaping DictationController.Receive) {
            self.options = options
            self.receive = receive
        }

        func final(_ text: String, raw: String = "spoken") {
            receive(.transcript(text, raw: raw, notes: [], outputLanguage: nil))
        }
    }

    @MainActor private final class Connection: DictationSession {
        let trace: Trace
        let fails: Bool

        init(_ trace: Trace, fails: Bool) {
            self.trace = trace
            self.fails = fails
        }

        func startCapture() throws -> @MainActor () -> Void {
            trace.actions.append("start")
            if fails { throw PCMStreamerError.noMicrophone }
            trace.capturing = true
            return { [trace] in
                trace.capturing = false
                trace.actions.append("release")
            }
        }

        func stop() { trace.actions.append("stop") }
        func cancel() { trace.actions.append("cancel") }
    }

    private struct Paste: Equatable {
        let text: String
        let delete: Int
        let fallback: String?
    }

    @MainActor private final class Probe: DictationOverlay {
        var canStop = false
        var mode: DictationMode?
        var onStop: (@MainActor () -> Void)?
        var isFlashing: Bool { false }
        var card: OverlayContent?
        func show(_ content: OverlayContent) { card = content }
        func hide() { card = nil }
        func flash(_ content: OverlayContent, for seconds: Double, then next: @escaping @MainActor () -> OverlayContent?) {
            card = content
        }

        var fails = false
        var talk = false
        var sessions: [Trace] = []
        var usage: [Bool] = []
        var usable = true
        var starting = false
        var wait: HostSupervisor.Wait?
        var fast = false
        var requestedFast: [Bool] = []
        var target: InsertTarget?
        var targetReads = 0
        var input: DictationController.InputEvent?
        var installs = 0
        var removals = 0
        var pairs: [String: Set<String>] = [:]
        var translationStarts = 0
        var translations: [TranslatedSentence] = []
        var endings = 0
        var refreshes = 0
        var attempts: [Paste] = []
        var pasteWorks = true
        var pasted: [String] = []
        var copied: [String] = []
        let settings: AppSettings
        let directory: URL
        let history: History

        init(settings: AppSettings, directory: URL) {
            self.settings = settings
            self.directory = directory
            history = History(directory: directory, settings: settings)
        }

        func saved() throws -> [HistoryEntry] {
            let file = directory.appendingPathComponent("history.json")
            return try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
        }

        func expectNoOutput() {
            #expect(attempts.isEmpty)
            #expect(pasted.isEmpty)
            #expect(copied.isEmpty)
            #expect(history.entries.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.json").path))
        }
    }

    private func exercise(_ body: (DictationController, Probe) throws -> Void) throws {
        try withTestDefaults { defaults in
            // Seed before init. Changing speed afterwards would notify the real supervisor.
            defaults.set(SpeechSpeed.fast.rawValue, forKey: "speechSpeed")
            let settings = AppSettings(defaults: defaults)
            settings.holdToTalk = true
            settings.insertMode = .asYouSpeak
            settings.keepHistory = true
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("t03-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer {
                do { try FileManager.default.removeItem(at: directory) }
                catch { Issue.record("Temporary history cleanup failed: \(error)") }
            }
            let p = Probe(settings: settings, directory: directory)
            let controller = DictationController(inputs: .init(
                settings: settings, history: { p.history }, overlay: p,
                talkIsLive: { p.talk }, hostUsable: { p.usable }, hostStarting: { p.starting },
                walkthrough: { nil }, translationKey: { false }, translationPairs: { p.pairs },
                startTranslation: { p.translationStarts += 1 },
                logTranslation: { p.translations.append(TranslatedSentence(source: $0, translation: $1, language: $2)) },
                fastAvailable: { p.fast },
                wait: { _, fast in
                    p.requestedFast.append(fast)
                    return p.wait
                },
                context: { ["app": "Fixture"] },
                source: { HistorySource(session: UUID(), app: "Fixture", appID: nil) },
                selection: { nil }, vocabulary: { ([], []) },
                open: { options, receive in
                    let trace = Trace(options, receive)
                    p.sessions.append(trace)
                    let connection = Connection(trace, fails: p.fails)
                    trace.owner = connection
                    return connection
                },
                usage: { p.usage.append($0) },
                stopTask: { p.sessions.last?.actions.append("stopTask") },
                endTranslation: { p.endings += 1 }, refresh: { p.refreshes += 1 },
                target: { _ in p.targetReads += 1; return p.target },
                paste: { _, text, delete, fallback in
                    if p.target == nil {
                        #expect(delete == 0)
                        #expect(fallback == text)
                    }
                    p.attempts.append(Paste(text: text, delete: delete, fallback: fallback))
                    if p.pasteWorks { p.pasted.append(text) }
                    return p.pasteWorks
                },
                copy: { p.copied.append($0) }, offerAccess: { _ in nil },
                monitor: { notify in
                    p.installs += 1
                    p.input = notify
                    return p.installs
                },
                removeMonitor: { token in
                    #expect((token as? Int) == p.installs)
                    p.removals += 1
                    p.input = nil
                }
            ))
            defer {
                if controller.status == .listening || controller.status == .finishing {
                    p.sessions.last?.receive(.failed("test cleanup"))
                }
                #expect(p.input == nil)
                #expect(p.installs == p.removals)
                for trace in p.sessions {
                    #expect(!trace.capturing)
                    #expect(trace.owner == nil)
                }
            }
            try body(controller, p)
            #expect(controller.status != .listening && controller.status != .finishing)
        }
    }

    @Test func startupFailureReleasesOnlyItsOwnResources() throws {
        try exercise { controller, p in
            p.fails = true
            controller.toggle(.transcribe)
            let failed = try #require(p.sessions.first)
            #expect(controller.status == .error(PCMStreamerError.noMicrophone.localizedDescription))
            #expect(failed.actions == ["start", "cancel"])
            #expect(failed.owner == nil)
            #expect(p.usage.isEmpty)
            p.expectNoOutput()

            p.fails = false
            controller.toggle(.transcribe)
            try #require(p.sessions.count == 2)
            let next = p.sessions[1]
            #expect(next.capturing)
            failed.receive(.failed("late"))
            #expect(controller.status == .listening)
            next.final("Recovered.")
            next.receive(.done)
            #expect(controller.status == .idle)
            #expect(p.pasted == ["Recovered."])
            #expect(p.usage == [true, false])
        }
    }

    @Test func refusingDuringTalkDoesNotReleaseTalk() throws {
        try exercise { controller, p in
            p.talk = true
            controller.toggle(.transcribe)
            #expect(controller.status == .idle)
            #expect(p.sessions.isEmpty)
            #expect(p.usage.isEmpty)
            p.expectNoOutput()
        }
    }

    @Test func cancelledCallbacksCannotTakeOverANewSession() throws {
        try exercise { controller, p in
            controller.hold(.transcribe, .start)
            let old = try #require(p.sessions.first)
            #expect(old.options.pushToTalk)
            #expect(old.options.mode == .transcribe)
            #expect(old.options.speed == "accurate")
            #expect(old.options.context == ["app": "Fixture"])
            #expect(p.requestedFast == [false])
            old.receive(.partial("one"))
            old.receive(.partial("two"))
            #expect(p.card == .live("two"))
            p.expectNoOutput()
            controller.hold(.transcribe, .cancel)
            #expect(controller.status == .idle)
            #expect(old.actions == ["start", "release", "cancel"])
            #expect(old.owner == nil)
            #expect(!old.capturing)
            p.expectNoOutput()

            controller.toggle(.transcribe)
            try #require(p.sessions.count == 2)
            let current = p.sessions[1]
            #expect(!current.options.pushToTalk)
            current.receive(.partial("current"))
            old.receive(.partial("stale"))
            old.final("Old.")
            old.receive(.failed("old failure"))
            old.receive(.done)
            #expect(p.card == .live("current"))
            #expect(controller.status == .listening)
            #expect(current.capturing)
            #expect(current.actions == ["start"])
            #expect(p.usage == [true, false, true])
            p.expectNoOutput()
            current.final("New.")
            current.receive(.done)
            #expect(controller.status == .idle)
            #expect(p.usage == [true, false, true, false])
            #expect(p.pasted == ["New."])
            #expect(try p.saved().map(\.text) == ["New."])
            #expect(p.copied.isEmpty)
        }
    }

    @Test func stopDrainsDistinctSentencesOnce() throws {
        try exercise { controller, p in
            controller.toggle(.transcribe)
            let a = try #require(p.sessions.first)
            a.receive(.partial("preview"))
            p.expectNoOutput()
            controller.toggle(.transcribe)
            #expect(controller.status == .finishing)
            #expect(!a.capturing)
            #expect(a.actions == ["start", "stopTask", "release", "stop"])
            #expect(p.usage == [true])
            a.final("Again.")
            a.final("Again.")
            #expect(p.pasted == ["Again.", "Again."])
            a.receive(.done)
            a.receive(.done)
            a.receive(.failed("late"))
            a.final("Too late.")
            #expect(controller.status == .idle)
            #expect(a.actions == ["start", "stopTask", "release", "stop", "cancel"])
            #expect(p.usage == [true, false])
            #expect(p.pasted == ["Again.", "Again."])
            #expect(p.copied.isEmpty)
            let entries = try p.saved()
            #expect(entries.map(\.text) == p.pasted)
            let id = try #require(entries.first?.session)
            #expect(entries.allSatisfy { $0.session == id && $0.app == "Fixture" })
            #expect(p.endings == 1)
            #expect(p.refreshes == 1)
            controller.toggle(.transcribe)
            try #require(p.sessions.count == 2)
            let next = p.sessions[1]
            a.receive(.done)
            a.receive(.failed("old"))
            a.final("Late.")
            #expect(next.capturing)
            #expect(p.usage == [true, false, true])
            next.final("Next.")
            next.receive(.done)
            #expect(p.pasted == ["Again.", "Again.", "Next."])
            let saved = try p.saved()
            #expect(saved.count == 3)
            let nextID = try #require(saved.first?.session)
            #expect(nextID != id)
            #expect(p.usage == [true, false, true, false])
        }
    }

    @Test(arguments: [true, false])
    func summaryPreservesSpeechOnFailure(success: Bool) throws {
        try exercise { controller, p in
            p.settings.summaryForm = .bullets
            p.fast = true
            controller.toggle(.summarize)
            let a = try #require(p.sessions.first)
            #expect(a.options.mode == .summarize)
            #expect(a.options.speed == "fast")
            #expect(a.options.form == "bullets")
            #expect(a.options.context == ["app": "Fixture"])
            #expect(!a.options.pushToTalk)
            #expect(p.requestedFast == [true])
            a.receive(.partial("preview"))
            controller.toggle(.summarize)
            p.expectNoOutput()
            if success {
                a.final("Brief.", raw: " Full speech. ")
            } else {
                a.receive(.summaryFailed(raw: " Full speech. "))
            }
            a.receive(.done)
            #expect(controller.status == .idle)
            #expect(p.pasted == (success ? ["Brief."] : []))
            #expect(p.copied == (success ? [] : ["Full speech."]))
            let entries = try p.saved()
            try #require(entries.count == 1)
            #expect(entries[0].mode == .summarize)
            #expect(entries[0].text == "Full speech.")
            #expect(entries[0].summary == (success ? "Brief." : nil))
        }
    }

    @Test func historyOptOutStillAllowsInsertion() throws {
        try exercise { controller, p in
            p.settings.keepHistory = false
            controller.toggle(.transcribe)
            let a = try #require(p.sessions.first)
            a.final("Private.")
            a.receive(.done)
            #expect(p.pasted == ["Private."])
            #expect(p.copied.isEmpty)
            #expect(p.history.entries.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: p.directory.appendingPathComponent("history.json").path))
        }
    }

    @Test func sessionFailureKeepsCommittedTextOnly() throws {
        try exercise { controller, p in
            controller.toggle(.transcribe)
            let a = try #require(p.sessions.first)
            a.final("Saved.")
            a.receive(.partial("unfinished"))
            a.receive(.failed("offline"))
            a.receive(.done)
            #expect(controller.status == .error("offline"))
            #expect(a.actions == ["start", "release", "cancel"])
            #expect(p.usage == [true, false])
            #expect(p.pasted == ["Saved."])
            #expect(p.copied.isEmpty)
            #expect(try p.saved().map(\.text) == ["Saved."])
        }
    }

    enum Refusal: CaseIterable { case offline, starting, loading }

    @Test(arguments: Refusal.allCases)
    func unavailableHostNeverAcquiresUsage(reason: Refusal) throws {
        try exercise { controller, p in
            p.usable = reason == .loading
            p.starting = reason == .starting
            if reason == .loading { p.wait = .loading(.asr) }
            controller.toggle(.transcribe)
            #expect(controller.status == .idle)
            #expect(p.sessions.isEmpty)
            #expect(p.usage.isEmpty)
            #expect(p.requestedFast == (reason == .loading ? [false] : []))
            let card = try #require(p.card)
            guard case .error(let message) = card else {
                Issue.record("Missing refusal message")
                return
            }
            switch reason {
            case .offline: #expect(message == tr("The host isn't running: see Settings → Host.", "主机没有运行：见「设置 → 主机」。"))
            case .starting: #expect(message == tr("The host is still starting; try again in a moment.", "主机还在启动，请稍后再试。"))
            case .loading: #expect(message == DictationController.describe(.loading(.asr)))
            }
            p.expectNoOutput()
        }
    }

    enum Translation: CaseIterable { case unavailable, paired, fixed }

    @Test(arguments: Translation.allCases)
    func translationRespectsHostPairsAndResolvedTargets(scenario: Translation) throws {
        try exercise { controller, p in
            p.settings.targetLanguage = "en"
            p.settings.pairedLanguage = scenario == .fixed ? nil : "zh"
            p.pairs = scenario == .paired ? ["en": ["zh"]] : [:]
            controller.toggle(.translate)
            if scenario == .unavailable {
                #expect(controller.status == .idle)
                #expect(p.sessions.isEmpty)
                #expect(p.requestedFast.isEmpty)
                #expect(p.usage.isEmpty)
                #expect(p.translationStarts == 0)
                #expect(p.translations.isEmpty)
                p.expectNoOutput()
            } else {
                let a = try #require(p.sessions.first)
                #expect(a.options.mode == .translate)
                #expect(a.options.outputLanguage == "en")
                #expect(a.options.pairedLanguage == (scenario == .paired ? "zh" : nil))
                #expect(p.translationStarts == 1)
                let target = scenario == .paired ? "zh" : nil
                a.receive(.transcript("Result.", raw: "Source", notes: [], outputLanguage: target))
                a.receive(.translationFailed(raw: "Missed", outputLanguage: target))
                a.receive(.done)
                #expect(controller.status == .idle)
                #expect(p.usage == [true, false])
                #expect(p.endings == 1)
                #expect(p.translations.map(\.source) == ["Source", "Missed"])
                #expect(p.translations.map(\.translation) == ["Result.", nil])
                let language = scenario == .paired ? "zh" : "en"
                #expect(p.translations.map(\.language) == [language, language])
                #expect(p.pasted == ["Result."])
                #expect(p.copied.isEmpty)
                let saved = try p.saved()
                #expect(saved.map(\.text) == ["Source"])
                #expect(saved.first?.translation == "Result.")
            }
        }
    }

    enum Movement: CaseIterable { case sameField, unknown, app, field, input }

    @Test(arguments: Movement.allCases)
    func cursorControlsTheNextPaste(movement: Movement) throws {
        try exercise { controller, p in
            let field = AXUIElementCreateApplication(42)
            p.target = InsertTarget(pid: 42, element: field)
            controller.toggle(.transcribe)
            let a = try #require(p.sessions.first)
            let first = "I went to the store."
            let second = "And bought milk."
            a.final(first)
            let notify = try #require(p.input)
            switch movement {
            case .sameField:
                notify(.keyDown, 9, true)
                notify(.keyDown, UInt16(kVK_Escape), false)
            case .unknown: p.target = InsertTarget(pid: 42, element: nil)
            case .app: p.target = InsertTarget(pid: 43, element: field)
            case .field: p.target = InsertTarget(pid: 42, element: AXUIElementCreateApplication(43))
            case .input: notify(.leftMouseDown, nil, false)
            }
            a.final(second)
            let expected = switch movement {
            case .sameField: Paste(text: ", and bought milk.", delete: 1, fallback: second)
            case .unknown: Paste(text: " And bought milk.", delete: 0, fallback: second)
            default: Paste(text: second, delete: 0, fallback: second)
            }
            #expect(p.attempts == [Paste(text: first, delete: 0, fallback: first), expected])
            #expect(p.installs == 1)
            a.receive(.done)
            #expect(p.removals == 1)
            #expect(p.copied.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func failedPasteOffersTheWholeSentenceAndAllowsRecovery(cjk: Bool) throws {
        try exercise { controller, p in
            p.target = InsertTarget(pid: 42, element: AXUIElementCreateApplication(42))
            controller.toggle(.transcribe)
            let a = try #require(p.sessions.first)
            let first = "I went to the store."
            let second = cjk ? "牛奶。" : "And bought milk."
            a.final(first)
            let reads = p.targetReads
            p.pasteWorks = false
            a.final(second)
            #expect(p.targetReads == reads + 1)
            #expect(p.pasted == [first])
            #expect(controller.status == .listening)
            let card = try #require(p.card)
            guard case .error(let message) = card else {
                Issue.record("Missing paste failure message")
                return
            }
            #expect(message.hasSuffix(second))
            p.pasteWorks = true
            a.final("Recovered.")
            a.receive(.done)
            try #require(p.attempts.count == 3)
            #expect(p.attempts[0] == Paste(text: first, delete: 0, fallback: first))
            let failed = cjk ? Paste(text: second, delete: 0, fallback: second)
                             : Paste(text: ", and bought milk.", delete: 1, fallback: second)
            #expect(p.attempts[1] == failed)
            #expect(p.attempts[2].fallback == "Recovered.")
            #expect(p.attempts[2].delete == 0)
            #expect(p.pasted.map { $0.trimmingCharacters(in: .whitespaces) } == [first, "Recovered."])
            #expect(p.copied.isEmpty)
            let saved = try p.saved()
            #expect(saved.map(\.text) == ["Recovered.", second, first])
            // Keep the observed spacing visible without defining a new recovery policy.
            print("Paste recovery (same field): \(p.attempts), target reads: \(p.targetReads), saved: \(saved.map(\.text))")
        }
    }

    enum Confirmation: CaseIterable { case same, moved, unknown, failedSession }

    @Test(arguments: Confirmation.allCases)
    func confirmUsesTheOriginalTarget(scenario: Confirmation) throws {
        try exercise { controller, p in
            p.settings.insertMode = .afterConfirm
            p.target = InsertTarget(pid: 42, element: scenario == .unknown ? nil : AXUIElementCreateApplication(42))
            controller.toggle(.transcribe)
            let a = try #require(p.sessions.first)
            a.final("I went to the store.")
            a.final("And bought milk.")
            #expect(p.attempts.isEmpty)
            let draft = "I went to the store, and bought milk."
            if scenario == .failedSession {
                a.receive(.failed("offline"))
                #expect(controller.status == .error("offline"))
            } else {
                a.receive(.done)
                #expect(controller.status == .idle)
            }
            #expect(p.attempts.isEmpty)
            #expect(p.copied.isEmpty)
            if scenario == .moved {
                p.target = InsertTarget(pid: 42, element: AXUIElementCreateApplication(43))
            }
            controller.toggle(.transcribe)
            #expect(p.sessions.count == 1)
            #expect(p.usage == [true, false])
            if scenario == .moved {
                #expect(p.attempts.isEmpty)
                #expect(p.copied == [draft])
            } else {
                #expect(p.attempts == [Paste(text: draft, delete: 0, fallback: nil)])
                #expect(p.copied.isEmpty)
            }
            #expect(try p.saved().count == 2)
        }
    }
}
