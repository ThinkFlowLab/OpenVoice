import Foundation
import Network
import Testing
@testable import OpenVoice

/// Poll an observable condition, never infer success from elapsed time.
@MainActor
private func waitFor(_ description: String, until ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !ready() {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for \(description)")
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Loopback only. All connection state and frame recording live on queue.
/// Leave the accepted connection unstarted until the test opens the gate.
private final class SlowHost: @unchecked Sendable {
    enum Message: Equatable { case text(String), data(Data) }

    // Confined to the connection's queue. A pending send retains just this
    // peer's intent, even after disconnect, reconnect or fixture release.
    final class SendState: @unchecked Sendable {
        var ending = false

        func unexpected(_ error: NWError?, cleanupClose: Bool = false) -> NWError? {
            guard ending, case .posix(let code)? = error else { return error }
            switch code {
            case .ECANCELED, .ENOTCONN: return nil
            // Only the redundant Close after a terminal reply may race a
            // broken pipe or reset. Required replies still report both.
            case .EPIPE, .ECONNRESET: return cleanupClose ? nil : error
            default: return error
            }
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "SlowHost")
    private var peer: NWConnection?
    private var sends = SendState()
    private var messages: [Message] = []
    private var peerEnded = false
    private var localClose = false
    private var observations: [String] = []
    private var stopped = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.peer == nil else { connection.cancel(); return }
            peer = connection
            sends = SendState()
            peerEnded = false
            localClose = false
            observations.append("accepted")
        }
    }

    @MainActor
    func start() async throws -> UInt16 {
        listener.start(queue: queue)
        try await waitFor("listener port") { (listener.port?.rawValue ?? 0) != 0 }
        return try #require(listener.port?.rawValue)
    }

    var received: [Message] { queue.sync { messages } }
    var connectionLog: [String] { queue.sync { observations } }

    @MainActor
    func waitForPeerEnd(until deadline: ContinuousClock.Instant = ContinuousClock.now + .seconds(5)) async throws {
        while !queue.sync(execute: { peerEnded }) {
            try #require(ContinuousClock.now < deadline, "No peer termination: \(connectionLog)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    func waitForClient() async throws {
        try await waitFor("incoming connection") { queue.sync { peer != nil } }
    }

    func open() throws {
        try queue.sync {
            let connection = try #require(peer)
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.peer === connection else { return }
                self.observations.append("state \(state)")
                // This peer was accepted but not started until open(). Cancellation
                // can end the upgrade without delivering a WebSocket close frame.
                guard !self.localClose else { return }
                switch state {
                case .failed, .cancelled: self.peerEnded = true
                default: break
                }
            }
            connection.start(queue: queue)
            receive(on: connection)
        }
    }

    func disconnect() throws {
        try queue.sync {
            let connection = try #require(peer)
            sends.ending = true
            localClose = true
            observations.append("fixture disconnect")
            connection.forceCancel()
            peer = nil
            messages = []
        }
    }

    func shutdown() {
        queue.sync {
            stopped = true
            sends.ending = true
            localClose = true
            observations.append("fixture shutdown")
            listener.cancel()
            peer?.cancel()
            peer = nil
        }
    }

    // Client cancellation can finish pending sends before we observe peer end.
    func expectPeerClose() {
        queue.sync { sends.ending = true }
    }

    func send(_ text: String, endsSession: Bool = false) throws {
        try send(Data(text.utf8), metadata: NWProtocolWebSocket.Metadata(opcode: .text), endsSession: endsSession)
    }

    func close(_ code: NWProtocolWebSocket.CloseCode = .protocolCode(.normalClosure)) throws {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = code
        try send(Data(), metadata: metadata, endsSession: true)
    }

    private func send(_ data: Data, metadata: NWProtocolWebSocket.Metadata, endsSession: Bool) throws {
        try queue.sync {
            let connection = try #require(peer)
            // Snapshot the frame's role before Close itself marks teardown.
            // A Close without Done is the stimulus in a separate failure test.
            let cleanupClose = metadata.opcode == .close && sends.ending
            if cleanupClose && peerEnded { return }
            if endsSession { sends.ending = true }
            if metadata.opcode == .close {
                localClose = true
                observations.append("fixture close \(metadata.closeCode)")
            }
            let context = NWConnection.ContentContext(identifier: "reply", metadata: [metadata])
            let completion = NWConnection.SendCompletion.contentProcessed { [sends] error in
                if let failure = sends.unexpected(error, cleanupClose: cleanupClose) {
                    Issue.record("Host send failed: \(failure), cleanupClose=\(cleanupClose), ending=\(sends.ending)")
                }
            }
            connection.send(content: data, contentContext: context, isComplete: true, completion: completion)
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] content, context, complete, error in
            guard let self, self.peer === connection else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            let eof = complete && context?.isFinal == true && content == nil
            if error != nil || metadata?.opcode == .close || eof {
                observations.append("receive eof=\(eof) close=\(metadata?.opcode == .close) error=\(String(describing: error))")
                if !localClose { peerEnded = true }
                localClose = true
                connection.cancel()
                return
            }
            guard complete, let content else {
                observations.append("receive complete=\(complete) bytes=\(content?.count ?? 0)")
                return
            }
            switch metadata?.opcode {
            case .text: messages.append(.text(String(decoding: content, as: UTF8.self)))
            case .binary: messages.append(.data(content))
            default: break
            }
            receive(on: connection)
        }
    }
}

struct HostListenSessionTests {
    @Test func confirmActionLabel() {
        let event: [String: Any] = ["label": "mac: create_reminder", "name": "create_reminder",
                                    "arguments": ["title": "Call Ali", "due": "15:00"]]
        #expect(HostListenSession.actionLabel(event) == "mac: create_reminder (due: 15:00, title: Call Ali)")
        #expect(HostListenSession.actionLabel(["name": "now"]) == "now")
    }

    /// Clean-up turns Transcribe into the host's polish; it never changes
    /// Translate or Agent.
    @Test func cleanUpAsksForPolish() {
        #expect(HostListenSession.hostMode(.transcribe, cleanUp: true) == "polish")
        #expect(HostListenSession.hostMode(.transcribe, cleanUp: false) == "transcribe")
        #expect(HostListenSession.hostMode(.translate, cleanUp: true) == "translate")
        #expect(HostListenSession.hostMode(.respond, cleanUp: true) == "respond")
    }

    /// Summary is push-to-talk, so everything said between the two taps is
    /// one utterance, summarized once, in the chosen form.
    @Test func summaryIsOneUtteranceInTheChosenForm() throws {
        func start(_ mode: DictationMode, form: String?) throws -> [String: Any] {
            let session = HostListenSession(hostBaseURL: URL(string: "http://127.0.0.1:9")!, mode: mode, outputLanguage: nil,
                                            endSilenceMs: 512, dictionary: [], speed: "accurate", cleanUp: false, form: form) { _ in }
            defer { session.cancel() }
            return try #require(JSONSerialization.jsonObject(with: Data(session.startMessage.utf8)) as? [String: Any])
        }
        let summary = try start(.summarize, form: "bullets")
        let options = try #require(summary["options"] as? [String: Any])
        #expect(options["mode"] as? String == "summarize")
        #expect(options["form"] as? String == "bullets")
        #expect((summary["vad"] as? [String: Any])?["model"] as? String == "off")

        let transcribe = try start(.transcribe, form: nil)
        #expect((transcribe["options"] as? [String: Any])?["form"] == nil)
        #expect((transcribe["vad"] as? [String: Any])?["model"] as? String == "silero")
    }

    /// A summary that failed carries the transcript as `text`: it must not
    /// be pasted as if it were the summary.
    @Test func failedSummaryIsItsOwnEvent() {
        guard case .summaryFailed(let raw) = HostListenSession.finalEvent(
            ["text": "uh the plan", "raw": "uh the plan", "warnings": ["summarize_failed"]]) else {
            Issue.record("not summaryFailed"); return
        }
        #expect(raw == "uh the plan")
        guard case .transcript(let text, _, _) = HostListenSession.finalEvent(
            ["text": "Short.", "raw": "Short.", "warnings": ["summary_not_needed"]]) else {
            Issue.record("a short summary is still pasted"); return
        }
        #expect(text == "Short.")
        guard case .transcript(_, _, let notes) = HostListenSession.finalEvent(
            ["text": "Friday.", "raw": "when is it", "notes": ["/n/plan.md"]]) else {
            Issue.record("not a transcript"); return
        }
        #expect(notes == ["/n/plan.md"])  // shown under Agent's answer
    }

    /// Audio from before the handshake finishes reaches the host after
    /// `start`, in order, so the first word isn't lost.
    @Test @MainActor func audioBeforeHandshakeIsSentAfterStart() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let session = HostListenSession(hostBaseURL: URL(string: "http://127.0.0.1:\(port)")!, mode: .transcribe, outputLanguage: nil,
                                        endSilenceMs: 512, dictionary: [], speed: "accurate", cleanUp: true) { _ in }
        defer { session.cancel() }
        try await host.waitForClient()
        var deliveries: [HostRespond.Delivery] = []
        let chunks = (1...3).map { Data(repeating: UInt8($0), count: 3200) }
        for chunk in chunks { session.sendAudio(chunk) }
        session.confirm(id: "queued", approve: true) { deliveries.append($0) }
        #expect(deliveries.isEmpty, "A queued control is not delivered before the handshake")

        try host.open()
        try await waitFor("start, three chunks and control send completion") {
            host.received.count >= 5 && deliveries.count == 1
        }
        let received = host.received

        try #require(received.count == 5)
        guard case .text(let start) = received[0] else { Issue.record("first message isn't start"); return }
        #expect(start.contains("\"type\":\"start\""))
        #expect(start.contains("\"mode\":\"polish\""))
        #expect(Array(received[1...3]) == chunks.map { .data($0) })
        guard case .text(let confirm) = received[4],
              let object = try JSONSerialization.jsonObject(with: Data(confirm.utf8)) as? [String: Any]
        else { Issue.record("queued confirmation wasn't sent last"); return }
        #expect(object["type"] as? String == "confirm")
        #expect(object["id"] as? String == "queued")
        #expect(object["approve"] as? Bool == true)
        #expect(deliveries == [.delivered])
    }

    @Test @MainActor func holdingStartsAPushToTalkSessionWithoutVoiceDetection() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let session = HostListenSession(hostBaseURL: URL(string: "http://127.0.0.1:\(port)")!, mode: .transcribe, outputLanguage: nil,
                                        endSilenceMs: 512, dictionary: [], speed: "accurate", cleanUp: true,
                                        pushToTalk: true) { _ in }
        defer { session.cancel() }
        try await host.waitForClient()
        try host.open()
        try await waitFor("push-to-talk start") { !host.received.isEmpty }
        let received = host.received
        guard case .text(let start)? = received.first,
              let vad = (try JSONSerialization.jsonObject(with: Data(start.utf8)) as? [String: Any])?["vad"] as? [String: Any]
        else { Issue.record("no start message"); return }
        #expect(vad["model"] as? String == "off")
        #expect(vad["end_silence_ms"] == nil)
    }

    /// Exercise the JSON receive path: only ordinary dictation suppresses a
    /// numbered replay, and the set belongs to one HostListenSession.
    @Test @MainActor func numberedFinalReplaysAreScopedToDictationConnections() async throws {
        let first = #"{"type":"final","utterance":41,"result":{"text":"Again.","raw":"again"}}"#
        let second = #"{"type":"final","utterance":42,"result":{"text":"Again.","raw":"again"}}"#
        let unnumbered = #"{"type":"final","result":{"text":"Again.","raw":"again"}}"#

        let dictation = try await receiveFinals(mode: .transcribe, voice: nil, frames: [first, first, second, unnumbered])
        #expect(transcriptLines(dictation) == Array(repeating: "again|Again.", count: 3))

        let agent = try await receiveFinals(mode: .respond, voice: nil, frames: [first, first])
        #expect(transcriptLines(agent) == Array(repeating: "again|Again.", count: 2))

        // TalkAudio is deliberately not started: this exercises Talk routing
        // without opening a microphone or audio device.
        let talk = try await receiveFinals(mode: .respond, voice: TalkAudio(), frames: [first, first])
        #expect(talkAnswerLines(talk) == Array(repeating: "again|Again.", count: 2))

        let nextConnection = try await receiveFinals(mode: .transcribe, voice: nil, frames: [first])
        #expect(transcriptLines(nextConnection) == ["again|Again."])
    }

    @MainActor
    private func receiveFinals(mode: DictationMode, voice: TalkAudio?, frames: [String]) async throws -> [HostListenSession.Event] {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let captured = CapturedListenEvents()
        let session = HostListenSession(hostBaseURL: URL(string: "http://127.0.0.1:\(port)")!, mode: mode,
                                        outputLanguage: nil, endSilenceMs: 512, dictionary: [], speed: "accurate",
                                        cleanUp: false, voice: voice) { captured.values.append($0) }
        defer { session.cancel() }

        try await host.waitForClient()
        try host.open()
        try await waitFor("start frame") { !host.received.isEmpty }
        try host.send(#"{"type":"ready","request_id":"test"}"#)
        try await waitFor("ready event") { captured.values.contains(.ready) }
        for frame in frames { try host.send(frame) }
        try host.send(#"{"type":"done"}"#, endsSession: true)
        try host.close()
        try await waitFor("done after final frames") { captured.values.contains(.done) }
        return captured.values
    }

    private func transcriptLines(_ events: [HostListenSession.Event]) -> [String] {
        events.compactMap { event in
            guard case .transcript(let text, let raw, _) = event else { return nil }
            return "\(raw)|\(text)"
        }
    }

    private func talkAnswerLines(_ events: [HostListenSession.Event]) -> [String] {
        events.compactMap { event in
            guard case .talk(let talkEvent) = event,
                  case .answered(_, let question, let answer, _) = talkEvent else { return nil }
            return "\(question)|\(answer)"
        }
    }
}

@MainActor
private final class CapturedListenEvents {
    var values: [HostListenSession.Event] = []
}

/// Observe callbacks through delegate release and drain any already posted
/// main-queue work before checking the entire sequence (including duplicates).
@MainActor
private final class ListenTrace {
    private weak var delegate: HostListenSession?
    private(set) var events: [String] = []
    private(set) var ended = false

    private func record(_ event: HostListenSession.Event) {
        switch event {
        case .ready: events.append("ready")
        case .speechStart: events.append("speech_start")
        case .speechEnd: events.append("speech_end")
        case .partial(let text): events.append("partial \(text)")
        case .transcript(let text, let raw, _): events.append("final \(raw) -> \(text)")
        case .sentenceFailed(let message, _): events.append("sentence error \(message)")
        case .done: events.append("done"); ended = true
        case .failed(let reason): events.append("failed \(reason)"); ended = true
        default: events.append("unexpected \(event)")
        }
    }

    func run(port: UInt16, host: SlowHost, cancelling: Bool = false, observePeerEnd: Bool = false,
             releaseBy: ContinuousClock.Instant? = nil,
             exercise: @MainActor (HostListenSession) async throws -> Void) async throws {
        // Return from the async frame that owns the strong reference first.
        try await exerciseSession(port: port, host: host, cancelling: cancelling, exercise: exercise)
        defer { delegate?.cancel() }
        let deadline = releaseBy ?? (ContinuousClock.now + .seconds(5))
        while delegate != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // Fail on retention, but still check the events and attempt recovery.
        #expect(delegate == nil, "Delegate retained after 5s. Events \(events), peer \(host.connectionLog)")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        // Observe the peer after dropping the test's strong task owner, within
        // the same five seconds. The listener stays open throughout both checks.
        if observePeerEnd { try await host.waitForPeerEnd(until: deadline) }
    }

    private func exerciseSession(port: UInt16, host: SlowHost, cancelling: Bool,
                                 exercise: @MainActor (HostListenSession) async throws -> Void) async throws {
        let session = HostListenSession(hostBaseURL: URL(string: "http://127.0.0.1:\(port)")!,
                                        mode: .transcribe, outputLanguage: nil, endSilenceMs: 512,
                                        dictionary: [], speed: "accurate", cleanUp: true, pushToTalk: true) {
            self.record($0)
        }
        delegate = session
        do {
            try await host.waitForClient()
            try await exercise(session)
            if !cancelling { try await waitFor("done or failed") { ended } }
        } catch {
            session.cancel()
            throw error
        }
    }

    func ready(_ host: SlowHost) async throws {
        try host.open()
        try await waitFor("start") { !host.received.isEmpty }
        try checkStart(host.received[0])
        try host.send(#"{"type":"ready","request_id":"test"}"#)
        try await waitFor("ready callback") { !events.isEmpty }
        try #require(events == ["ready"])
    }

    func expectFailure(after prefix: [String]) throws {
        #expect(Array(events.dropLast()) == prefix)
        let last = try #require(events.last)
        #expect(last.hasPrefix("failed "))
    }
}

private func checkStart(_ message: SlowHost.Message) throws {
    guard case .text(let text) = message else { Issue.record("Expected a text start frame"); return }
    let start = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(start["type"] as? String == "start")
    let audio = try #require(start["audio"] as? [String: Any])
    #expect(audio["encoding"] as? String == "pcm_s16le")
    #expect(audio["sample_rate"] as? Int == 16000)
    #expect(audio["channels"] as? Int == 1)
}

private func checkStop(_ message: SlowHost.Message) throws {
    guard case .text(let text) = message else { Issue.record("Expected a text stop frame"); return }
    let stop = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String]
    #expect(stop == ["type": "stop"])
}

/// docs/reference.md, /v1/listen. Exercise the app's real URLSession task.
@MainActor
struct HostListenLifecycleTests {
    private let pcm = Data(repeating: 7, count: 3200)

    @Test func sendCancellationRequiresTeardownOfItsOwnConnection() {
        let first = SlowHost.SendState()
        let lateCompletion = { (error: NWError?) in first.unexpected(error) }
        #expect(first.unexpected(nil) == nil)
        #expect(first.unexpected(.posix(.EPIPE)) != nil)
        #expect(first.unexpected(.posix(.ECANCELED)) != nil)
        #expect(first.unexpected(.posix(.ENOTCONN)) != nil)
        #expect(first.unexpected(.posix(.ECONNRESET), cleanupClose: true) != nil)

        first.ending = true
        let next = SlowHost.SendState()
        #expect(lateCompletion(.posix(.ECANCELED)) == nil)
        #expect(lateCompletion(.posix(.ENOTCONN)) == nil)
        #expect(lateCompletion(.posix(.EPIPE)) != nil)
        #expect(lateCompletion(.posix(.ECONNRESET)) != nil)
        #expect(first.unexpected(.posix(.EPIPE), cleanupClose: true) == nil)
        #expect(first.unexpected(.posix(.ECONNRESET), cleanupClose: true) == nil)
        #expect(first.unexpected(.posix(.ENOBUFS), cleanupClose: true) != nil)
        #expect(next.unexpected(.posix(.ECANCELED)) != nil)
        #expect(next.unexpected(.posix(.ENOTCONN)) != nil)
    }

    @Test func stopDrainsFinalBeforeDoneAndClose() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        try await completeUtterance(host, port: port)
    }

    private func completeUtterance(_ host: SlowHost, port: UInt16) async throws {
        let trace = ListenTrace()
        try await trace.run(port: port, host: host) { session in
            try await trace.ready(host)
            session.sendAudio(pcm)
            try await waitFor("audio") { host.received.count >= 2 }
            #expect(host.received[1] == .data(pcm))
            try host.send(#"{"type":"speech_start","utterance":1,"start_ms":0}"#)
            try host.send(#"{"type":"partial","utterance":1,"text":"hel"}"#)
            try await waitFor("partial before stop") { trace.events.count >= 3 }
            session.stop()
            session.stop()
            session.sendAudio(Data([1, 2]))  // late microphone callback
            try await waitFor("stop") { host.received.count >= 3 }
            try checkStop(host.received[2])
            try host.send(#"{"type":"speech_end","utterance":1,"start_ms":0,"end_ms":100}"#)
            try host.send(#"{"type":"transcript","utterance":1,"raw":"hello","language":"en"}"#)
            try host.send(#"{"type":"final","utterance":1,"result":{"text":"Hello.","raw":"hello"}}"#)
            try host.send(#"{"type":"done"}"#, endsSession: true)
            try host.close()
        }
        #expect(trace.events == ["ready", "speech_start", "partial hel", "speech_end", "final hello -> Hello.", "done"])
        #expect(host.received.count == 3)
    }

    /// The host has finished its work but hasn't initiated the closing handshake.
    @Test func doneEndsTransportEvenWhenHostDelaysClose() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        defer {
            #expect(trace.events == ["ready", "done"])
            #expect(host.received.count == 2)
        }
        try await trace.run(port: port, host: host, observePeerEnd: true) { session in
            try await trace.ready(host)
            session.stop()
            try await waitFor("stop") { host.received.count >= 2 }
            try checkStop(host.received[1])
            try host.send(#"{"type":"done"}"#, endsSession: true)
        }
    }

    @Test func handshakeDisconnectFailsOnce() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        var deliveries: [HostRespond.Delivery] = []
        try await trace.run(port: port, host: host) { session in
            session.sendAudio(pcm)
            session.confirm(id: "queued", approve: true) { deliveries.append($0) }
            session.stop()
            // Refuse any transparent retry too.
            host.shutdown()
        }
        try await waitFor("buffered control failure") { deliveries.count == 1 }
        #expect(deliveries == [.failed])
        try trace.expectFailure(after: [])
    }

    @Test @MainActor func cancelFailsBufferedControlExactlyOnce() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        var deliveries: [HostRespond.Delivery] = []
        try await trace.run(port: port, host: host, cancelling: true) { session in
            session.confirm(id: "queued", approve: true) { deliveries.append($0) }
            #expect(deliveries.isEmpty)
            session.cancel()
            try await waitFor("buffered control cancellation") { deliveries.count == 1 }
            #expect(deliveries == [.failed])
            session.cancel()
            await Task.yield()
            #expect(deliveries == [.failed], "Repeated cancellation must not complete twice")
        }
        #expect(deliveries == [.failed])
    }

    @Test func disconnectAfterStopThenReconnect() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        try await trace.run(port: port, host: host) { session in
            try await trace.ready(host)
            session.sendAudio(pcm)
            session.stop()
            try await waitFor("audio and stop") { host.received.count >= 3 }
            #expect(host.received[1] == .data(pcm))
            try checkStop(host.received[2])
            try host.disconnect()
        }
        try trace.expectFailure(after: ["ready"])
        try await completeUtterance(host, port: port)
        try trace.expectFailure(after: ["ready"])
    }

    @Test func closeWithoutDoneIsFailureEvenWithNormalCloseCode() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        try await trace.run(port: port, host: host) { session in
            try await trace.ready(host)
            session.stop()
            try await waitFor("stop") { host.received.count >= 2 }
            try checkStop(host.received[1])
            try host.close()
        }
        try trace.expectFailure(after: ["ready"])
    }

    @Test func sessionErrorWinsOverConnectionEnd() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        try await trace.run(port: port, host: host) { _ in
            try await trace.ready(host)
            try host.send(#"{"type":"error","error":{"code":"bad_request","message":"bad frame","retryable":false}}"#, endsSession: true)
            try host.close(.protocolCode(.policyViolation))
        }
        #expect(trace.events == ["ready", "failed bad frame"])
    }

    // F1: releasing the key before the upgrade must still finish the captured audio.
    @Test(arguments: [false, true])
    func stopDuringHandshakeFollowsStartAndBufferedAudio(repeatStop: Bool) async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        try await trace.run(port: port, host: host) { session in
            session.sendAudio(pcm)
            session.stop()
            if repeatStop {
                session.stop()
                session.sendAudio(Data([1, 2]))
            }
            try host.open()
            try await waitFor("start, buffered audio and stop") { host.received.count >= 3 }
            let frames = host.received
            try #require(frames.count == 3 && frames[1] == .data(pcm), "F1 received \(frames)")
            try checkStart(frames[0])
            try checkStop(frames[2])
            try host.send(#"{"type":"ready","request_id":"quick"}"#)
            try host.send(#"{"type":"speech_start","utterance":1,"start_ms":0}"#)
            try host.send(#"{"type":"speech_end","utterance":1,"start_ms":0,"end_ms":100}"#)
            try host.send(#"{"type":"error","utterance":1,"error":{"code":"backend_unavailable","message":"busy","retryable":false}}"#)
            try host.send(#"{"type":"done"}"#, endsSession: true)
            try host.close()
        }
        #expect(trace.events == ["ready", "speech_start", "speech_end", "sentence error busy", "done"])
        #expect(host.received.count == 3)
    }

    @Test(arguments: [false, true])
    func cancelDuringHandshakeDropsBufferedAudio(stopFirst: Bool) async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        defer {
            #expect(host.received.isEmpty, "Cancelled peer: \(host.connectionLog)")
            #expect(trace.events.isEmpty, "Cancelled session delivered \(trace.events)")
        }
        // The accepted peer is still gated. Queue a callback in this main
        // actor turn so cancellation is observable even if upgrade stalls.
        let deadline = ContinuousClock.now + .seconds(5)
        try await trace.run(port: port, host: host, cancelling: true, releaseBy: deadline) { session in
            session.sendAudio(pcm)
            if stopFirst { session.stop() }
            let buffered = session.startupState
            #expect(!buffered.isOpen)
            #expect(buffered.pendingBytes == pcm.count)
            #expect(buffered.stopRequested == stopFirst)
            #expect(buffered.pendingCount == (stopFirst ? 2 : 1))

            session.deliver(.partial("queued"))
            session.cancel()
            let afterCancel = session.startupState
            #expect(afterCancel.cancelled)
            #expect(afterCancel.pendingCount == 0)
            #expect(afterCancel.pendingBytes == 0)

            // Exercise the real delegate guard even if the network never upgrades.
            // didOpen sends on HostListenSession's stored task. This argument stays suspended.
            let url = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/listen"))
            let standIn = URLSession.shared.webSocketTask(with: url)
            defer { standIn.cancel() }
            session.urlSession(.shared, webSocketTask: standIn, didOpenWithProtocol: nil)
            #expect(!session.startupState.isOpen)

            // Allow a late upgrade without requiring the peer to open or end.
            try host.open()
        }

        // Keep the old peer and its receive loop alive through a full new
        // session. The deferred checks above include any late frames or events.
        let next = try SlowHost()
        defer { next.shutdown() }
        let nextPort = try await next.start()
        try await completeUtterance(next, port: nextPort)
    }

    @Test func cancelClosesWithoutStopOrFailure() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        try await trace.run(port: port, host: host, cancelling: true) { session in
            try await trace.ready(host)
            host.expectPeerClose()
            session.cancel()
            session.sendAudio(pcm)
            session.cancel()
            try await host.waitForPeerEnd()
        }
        #expect(host.received.count == 1)
        #expect(trace.events == ["ready"])
    }

    // F2: enqueue and cancel in one main actor turn. No race with the
    // network or the main queue, and no controller session ID guard.
    @Test func cancelSuppressesQueuedPartial() async throws {
        let host = try SlowHost()
        defer { host.shutdown() }
        let port = try await host.start()
        let trace = ListenTrace()
        try await trace.run(port: port, host: host, cancelling: true) { session in
            try await trace.ready(host)
            session.deliver(.partial("before"))
            try await waitFor("control partial") { trace.events.count >= 2 }
            try #require(trace.events == ["ready", "partial before"])
            host.expectPeerClose()
            session.deliver(.partial("queued"))
            session.cancel()
            session.deliver(.partial("after cancel"))
        }
        #expect(trace.events == ["ready", "partial before"])
    }
}
