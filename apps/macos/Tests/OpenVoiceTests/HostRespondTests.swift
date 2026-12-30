import Foundation
import Network
import Testing
@testable import OpenVoice

@MainActor
struct HostRespondTests {
    @Test func readsTheEventsAgentShows() {
        #expect(HostRespond.event("delta", data: #" {"text": "Otta"}"#) == .delta("Otta"))
        #expect(HostRespond.event("confirm", data: #"{"id": "c1", "name": "add_reminder", "label": "Add a reminder", "arguments": {}, "timeout_s": 60}"#)
                == .confirm(id: "c1", label: "Add a reminder"))
        #expect(HostRespond.event("final", data: #"{"mode": "respond", "raw": "Wi-Fi?", "text": "Maple-Guest.", "notes": ["/n/wifi.txt"]}"#)
                == .final(text: "Maple-Guest.", notes: ["/n/wifi.txt"]))
        #expect(HostRespond.event("error", data: #"{"code": "busy", "message": "The host is busy.", "retryable": true}"#)
                == .failed("The host is busy."))
    }

    @Test func skipsToolEventsAndWhatItCantRead() {
        #expect(HostRespond.event("tool", data: #"{"name": "web_search", "arguments": {}}"#) == nil)
        #expect(HostRespond.event("delta", data: "not json") == nil)
    }

    @Test func aFinalWithoutNotesHasNone() {
        #expect(HostRespond.event("final", data: #"{"text": ""}"#) == .final(text: "", notes: []))
    }

    @Test func readsTheMessageOfAnHTTPError() {
        let body = Data(#"{"error": {"code": "bad_request", "message": "Invalid request or options.", "retryable": false}}"#.utf8)
        #expect(HostRespond.errorMessage(in: body) == "Invalid request or options.")
        #expect(HostRespond.errorMessage(in: Data("oops".utf8)) == nil)
    }

    @Test func anAnswerIsDeliveredOnlyWhenTheHostTookIt() {
        #expect(HostRespond.delivery(status: 200) == .delivered)
        #expect(HostRespond.delivery(status: 404) == .gone)
        for status in [nil, 401, 429, 500, 503] { #expect(HostRespond.delivery(status: status) == .failed) }
    }
}

/// A real HTTP/1.1 peer for HostRespond.ask. Like CloudModelsTests' RedirectHost,
/// bind only to loopback. Keep the response open between HTTP chunks.
@MainActor
private final class RespondHost {
    private let listener: NWListener
    private var peer: NWConnection?
    private var request = Data()
    private(set) var clientClosed = false
    private var writing = false
    private var stopped = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, !self.stopped, self.peer == nil else { connection.cancel(); return }
                self.peer = connection
                connection.start(queue: .main)
                self.receive(connection)
            }
        }
        listener.start(queue: .main)
    }

    func shutdown() {
        stopped = true
        listener.cancel()
        peer?.cancel()
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, end, error in
            MainActor.assumeIsolated {
                guard let self, self.peer === connection else { return }
                if let data { self.request.append(data) }
                if end || error != nil {
                    self.clientClosed = true
                } else if self.request.count > 16_384 {
                    Issue.record("Unexpectedly large test request")
                    connection.cancel()
                } else {
                    // Keep reading after the POST to observe cancellation by the client.
                    self.receive(connection)
                }
            }
        }
    }

    /// Poll only observable state. A timeout fails the test, including on the
    /// paths where no more events are expected.
    func waitFor(_ description: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for \(description)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func checkRequest(_ question: String, history: [[String: String]]) async throws {
        let separator = Data("\r\n\r\n".utf8)
        try await waitFor("POST headers") { request.range(of: separator) != nil }
        let boundary = try #require(request.range(of: separator))
        let headers = String(decoding: request[..<boundary.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        #expect(headers.first == "POST /v1/respond?stream=1 HTTP/1.1")
        func field(_ name: String) throws -> String {
            let line = try #require(headers.dropFirst().first { $0.lowercased().hasPrefix(name + ":") })
            return line.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
        }
        let contentType = try field("content-type")
        #expect(contentType == "application/json")
        let contentLength = try field("content-length")
        let length = try #require(Int(contentLength))
        try #require((1...16_384).contains(length))
        try await waitFor("POST body") { request.count >= boundary.upperBound + length }
        let body = request[boundary.upperBound...]
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["text"] as? String == question)
        #expect(json["history"] as? [[String: String]] == history)
    }

    /// Each exchange has a separate consumer. Reuse the listener, port and
    /// production URLSession for recovery requests.
    func ask(_ question: String, history: [[String: String]] = [],
             respond: @MainActor (StreamAnswer) async throws -> Void) async throws -> [HostRespond.Event] {
        try await waitFor("listener") { (listener.port?.rawValue ?? 0) != 0 }
        let port = try #require(listener.port?.rawValue)
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let answer = StreamAnswer()
        let consumer = Task {
            for await event in HostRespond.ask(question, history: history, hostBaseURL: base) {
                answer.events.append(event)
            }
            answer.finished = true
        }
        answer.consumer = consumer
        defer {
            consumer.cancel()
            answer.consumer = nil
            peer?.cancel()
            peer = nil
            request = Data()
            clientClosed = false
        }
        try await checkRequest(question, history: history)
        try await respond(answer)
        try await waitFor("consumer to finish") { answer.finished }
        return answer.events
    }

    func waitForDisconnect() async throws {
        try await waitFor("client to close the unfinished response") { clientClosed }
    }

    func interrupt() throws {
        let connection = try #require(peer)
        connection.forceCancel()
    }

    private func write(_ data: Data) async throws {
        let connection = try #require(peer)
        writing = true
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.peer === connection else { return }
                if let error { Issue.record("HTTP fixture send failed: \(error)") }
                self.writing = false
            }
        })
        try await waitFor("HTTP write") { !writing }
    }

    func begin() async throws {
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
            + "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
        try await write(Data(headers.utf8))
    }

    func chunk(_ text: String) async throws {
        try await chunk(Data(text.utf8))
    }

    func chunk(_ bytes: Data) async throws {
        var data = Data("\(String(bytes.count, radix: 16))\r\n".utf8)
        data.append(bytes)
        data.append(contentsOf: "\r\n".utf8)
        try await write(data)
    }

    func endBody() async throws {
        try await write(Data("0\r\n\r\n".utf8))
    }

    func reject() async throws {
        let body = #"{"error":{"code":"bad_request","message":"Invalid question.","retryable":false}}"#
        let headers = "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        try await write(Data((headers + body).utf8))
    }
}

@MainActor
private final class StreamAnswer {
    var events: [HostRespond.Event] = []
    var finished = false
    var consumer: Task<Void, Never>?
}

@MainActor
struct HostRespondStreamingTests {
    private let preview = "event: delta\ndata: {\"text\":\"first\"}\n\n"
    private let finalEvent = "event: final\ndata: {\"text\":\"Complete.\",\"notes\":[\"/n/test\"]}\n\n"

    @Test func streamsBeforeEOFAndStopsAtFinal() async throws {
        let host = try RespondHost()
        defer { host.shutdown() }
        let history = [["role": "user", "content": "Earlier"], ["role": "assistant", "content": "OK"]]
        let events = try await host.ask("Next?", history: history) { answer in
            try await host.begin()
            // Split the next event inside a UTF-8 scalar at an HTTP chunk
            // boundary. No assumption about TCP packets or URLSession buffers.
            let prefix = preview + "event: delta\ndata: {\"text\":\""
            let suffix = "好\"}\n\nevent: delta\ndata: {\"text\":\"!\"}\n\n" + finalEvent
            var first = Data(prefix.utf8)
            first.append(contentsOf: suffix.utf8.prefix(1))
            try await host.chunk(first)
            // Nothing else goes on the wire until the consumer saw the first delta.
            try await host.waitFor("live preview") { !answer.events.isEmpty }
            try #require(answer.events == [.delta("first")])
            try #require(!answer.finished)
            try await host.chunk(Data(suffix.utf8.dropFirst()))
            // No terminating HTTP chunk. The protocol final must finish the stream.
        }
        #expect(events == [.delta("first"), .delta("好"), .delta("!"), .final(text: "Complete.", notes: ["/n/test"])])
    }

    @Test func httpFailureSurfacesHostMessage() async throws {
        let host = try RespondHost()
        defer { host.shutdown() }
        let events = try await host.ask("Invalid") { _ in try await host.reject() }
        #expect(events == [.failed("Invalid question.")])
        try await checkRecovery(host)
    }

    @Test func errorEventEndsAnOpenResponse() async throws {
        let host = try RespondHost()
        defer { host.shutdown() }
        let events = try await host.ask("Busy") { _ in
            try await host.begin()
            let error = #"{"code":"busy","message":"Please retry.","retryable":true}"#
            try await host.chunk(preview + "event: error\ndata: \(error)\n\n")
        }
        #expect(events == [.delta("first"), .failed("Please retry.")])
    }

    @Test func completeHTTPBodyWithoutTerminalEventFails() async throws {
        let host = try RespondHost()
        defer { host.shutdown() }
        let events = try await host.ask("Missing final") { _ in
            try await host.begin()
            try await host.chunk(preview)
            try await host.endBody()
        }
        // The fallback is localized. Either language must report the same failure.
        try #require(events.count == 2)
        #expect(events[0] == .delta("first"))
        #expect(events[1] == .failed("The host closed the answer.") || events[1] == .failed("Host 关闭了回答。"))
    }

    @Test func interruptedTransferFailsThenRecovers() async throws {
        let host = try RespondHost()
        defer { host.shutdown() }
        let events = try await host.ask("Interrupt") { answer in
            try await startPreview(host, answer)
            try host.interrupt()  // no terminating HTTP chunk
        }
        try #require(events.count == 2)
        #expect(events[0] == .delta("first"))
        guard case .failed(let message) = events[1] else {
            Issue.record("Interrupted transfer did not fail: \(events)")
            return
        }
        #expect(!message.isEmpty)
        try await checkRecovery(host)
    }

    @Test func cancellingConsumerReleasesRequestThenRecovers() async throws {
        let host = try RespondHost()
        defer { host.shutdown() }
        let events = try await host.ask("Cancel") { answer in
            try await startPreview(host, answer)
            let consumer = try #require(answer.consumer)
            try #require(!host.clientClosed)
            consumer.cancel()
            // The server sends neither EOF nor final and does not close first.
            try await host.waitForDisconnect()
        }
        #expect(events == [.delta("first")])
        try await checkRecovery(host)
    }

    private func startPreview(_ host: RespondHost, _ answer: StreamAnswer) async throws {
        try await host.begin()
        try await host.chunk(preview)
        try await host.waitFor("first delta") { !answer.events.isEmpty }
        try #require(answer.events == [.delta("first")])
        try #require(!answer.finished)
    }

    private func checkRecovery(_ host: RespondHost) async throws {
        let events = try await host.ask("Fresh request") { _ in
            try await host.begin()
            try await host.chunk("event: delta\ndata: {\"text\":\"new\"}\n\n" + finalEvent)
        }
        #expect(events == [.delta("new"), .final(text: "Complete.", notes: ["/n/test"])])
    }
}
