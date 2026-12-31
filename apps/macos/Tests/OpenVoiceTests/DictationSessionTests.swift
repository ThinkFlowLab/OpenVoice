import Foundation
import Testing
@testable import OpenVoice

@MainActor
struct DictationSessionTests {
    // Keep the callback after its transport dies, like work already queued for the main actor.
    @MainActor private final class Trace {
        let receive: DictationController.Receive
        weak var owner: Connection?
        var capturing = false
        var actions: [String] = []
        var finals = HostListenSession.Finals()

        init(_ receive: @escaping DictationController.Receive) { self.receive = receive }

        func final(_ number: Int, _ text: String, raw: String = "spoken") {
            if let event = finals.event(utterance: number, result: ["text": text, "raw": raw]) {
                receive(event)
            }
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
            #expect(pasted.isEmpty)
            #expect(copied.isEmpty)
            #expect(history.entries.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.json").path))
        }
    }

    private func exercise(_ body: (DictationController, Probe) throws -> Void) throws {
        try withTestDefaults { defaults in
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
                settings: settings, history: p.history, overlay: p,
                open: { receive in
                    let trace = Trace(receive)
                    p.sessions.append(trace)
                    let connection = Connection(trace, fails: p.fails)
                    trace.owner = connection
                    return connection
                },
                talkIsLive: { p.talk }, usage: { p.usage.append($0) },
                paste: { text, delete, fallback in
                    #expect(delete == 0)
                    #expect(fallback == text)
                    p.pasted.append(text)
                    return true
                },
                copy: { p.copied.append($0) }
            ))
            defer {
                if controller.status == .listening || controller.status == .finishing {
                    p.sessions.last?.receive(.failed("test cleanup"))
                }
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
            next.final(1, "Recovered.")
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
            current.receive(.partial("current"))
            old.receive(.partial("stale"))
            old.final(1, "Old.")
            old.receive(.failed("old failure"))
            old.receive(.done)
            #expect(p.card == .live("current"))
            #expect(controller.status == .listening)
            #expect(current.capturing)
            #expect(current.actions == ["start"])
            #expect(p.usage == [true, false, true])
            p.expectNoOutput()
            current.final(1, "New.")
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
            #expect(a.actions == ["start", "release", "stop"])
            #expect(p.usage == [true])
            a.final(1, "Again.")
            a.final(2, "Again.")
            #expect(p.pasted == ["Again.", "Again."])
            a.final(1, "Again.")
            a.receive(.done)
            a.receive(.done)
            a.receive(.failed("late"))
            a.final(3, "Too late.")
            #expect(controller.status == .idle)
            #expect(a.actions == ["start", "release", "stop", "cancel"])
            #expect(p.usage == [true, false])
            #expect(p.pasted == ["Again.", "Again."])
            #expect(p.copied.isEmpty)
            let entries = try p.saved()
            #expect(entries.map(\.text) == p.pasted)
            let id = try #require(entries.first?.session)
            #expect(entries.allSatisfy { $0.session == id })
        }
    }

    @Test(arguments: [true, false])
    func summaryPreservesSpeechOnFailure(success: Bool) throws {
        try exercise { controller, p in
            controller.toggle(.summarize)
            let a = try #require(p.sessions.first)
            a.receive(.partial("preview"))
            controller.toggle(.summarize)
            p.expectNoOutput()
            if success {
                a.final(1, "Brief.", raw: " Full speech. ")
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
            a.final(1, "Private.")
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
            a.final(1, "Saved.")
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
}
