import Foundation
import Network
import Synchronization
import Testing
@testable import OpenVoice

@Suite(.serialized)
struct CloudModelsTests {
    private let responseLimit = 4 * 1024 * 1024

    @Test func listsModelsWithTheDraftKeyAndNoBody() async throws {
        let session = stub(.http(200, #"{"data":[{"id":"second/v2"},{"id":""},{"id":"second/v2"},{"id":"  "},{"id":" First "}]}"#))
        defer { session.invalidateAndCancel() }
        let ids = try await CloudModels.discover(url: "https://api.example.com/prefix/v1/", key: "draft-key", session: session)
        #expect(ids == ["second/v2", " First "])
        let requests = Stub.state.withLock { $0.requests }
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.example.com/prefix/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer draft-key")
        #expect(request.httpBody == nil && request.httpBodyStream == nil)
        #expect(request.timeoutInterval == 8)
    }

    @Test func listsModelsOnAKeylessServer() async throws {
        let session = stub(.http(200, #"{"data":[{"id":"local"}]}"#))
        defer { session.invalidateAndCancel() }
        let ids = try await CloudModels.discover(url: "http://127.0.0.1:11434", key: "", session: session)
        #expect(ids == ["local"])
        let request = try #require(Stub.state.withLock { $0.requests.first })
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func preservesDistinctModelIDBytes() async throws {
        let body = #"{"data":[{"id":"caf\u00E9"},{"id":"cafe\u0301"},{"id":"caf\u00E9"}]}"#
        let session = stub(.http(200, body))
        defer { session.invalidateAndCancel() }
        let ids = try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        #expect(ids.map { Array($0.utf8) } == [Array("caf\u{00E9}".utf8), Array("cafe\u{0301}".utf8)])
    }

    @Test(arguments: [
        (302, CloudModels.Failure.redirected), (401, .authentication), (403, .authentication),
        (404, .unsupported), (405, .unsupported), (429, .rateLimited), (500, .server(500)), (501, .unsupported),
    ])
    func classifiesHTTPFailures(_ status: Int, _ failure: CloudModels.Failure) async {
        await expectFailure(.http(status, "provider error body"), failure)
    }

    @Test func distinguishesMalformedResponsesAndEmptyLists() async {
        await expectFailure(.http(200, "not JSON"), .invalidResponse)
        await expectFailure(.http(200, #"{"data":[{"model":"missing id"}]}"#), .invalidResponse)
        await expectFailure(.http(200, #"{"data":[]}"#), .emptyList)
        await expectFailure(.http(200, #"{"data":[{"id":" "},{"id":""}]}"#), .emptyList)
    }

    @Test func classifiesNetworkFailuresAndTimeouts() async {
        await expectFailure(.error(.notConnectedToInternet), .network)
        await expectFailure(.error(.timedOut), .network)
        await expectFailure(.error(.cancelled), .cancelled)
    }

    @Test func rejectsInvalidCredentialsOrURLsBeforeSendingARequest() async {
        let session = stub(.http(200, ""))
        defer { session.invalidateAndCancel() }
        await #expect(throws: CloudModels.Failure.invalidURL) {
            try await CloudModels.discover(url: "http://api.example.com", key: "draft-key", session: session)
        }
        await #expect(throws: CloudModels.Failure.invalidKey) {
            try await CloudModels.discover(url: "https://api.example.com", key: "invalid\nkey", session: session)
        }
        #expect(Stub.state.withLock { $0.requests.isEmpty })
    }

    @Test func acceptsAModelListAtTheResponseLimit() async throws {
        let json = #"{"data":[{"id":"boundary"}]}"#
        let body = json + String(repeating: " ", count: responseLimit - json.utf8.count)
        let session = stub(.http(200, body))
        defer { session.invalidateAndCancel() }
        let ids = try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        #expect(ids == ["boundary"])
    }

    @Test(.timeLimit(.minutes(1))) func oversizedStreamCancelsTheTransportBeforeEOF() async {
        let (stopped, stopSignal) = AsyncStream<Void>.makeStream()
        let session = stub(.stream(Data(repeating: 32, count: responseLimit + 1)), stopped: stopSignal)
        defer { session.invalidateAndCancel() }
        await #expect(throws: CloudModels.Failure.invalidResponse) {
            try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        }
        var events = stopped.makeAsyncIterator()
        #expect(await events.next() != nil)
    }

    @Test(.timeLimit(.minutes(1))) func rejectsRedirectsBeforeFollowingTheirTarget() async throws {
        let server = try RedirectHost()
        defer { server.listener.cancel() }
        let port = try await server.start()
        await #expect(throws: CloudModels.Failure.redirected) {
            try await CloudModels.discover(url: "http://127.0.0.1:\(port)", key: "draft-key")
        }
        let requests = server.requests.withLock { $0 }
        let original = try #require(requests.first)
        #expect(original.hasPrefix("GET /v1/models "))
        #expect(original.localizedCaseInsensitiveContains("\r\nAuthorization: Bearer draft-key\r\n"))
        #expect(requests.count == 1)
        #expect(!requests.contains { $0.hasPrefix("GET /redirect-target ") })
    }

    @Test(.timeLimit(.minutes(1))) func cancelsAnInFlightRequest() async {
        let (started, startedSignal) = AsyncStream<Void>.makeStream()
        let session = stub(.pending(startedSignal))
        defer { session.invalidateAndCancel() }
        let task = Task {
            try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CloudModels.Failure.cancelled) { try await task.value }
    }

    @Test(.timeLimit(.minutes(1))) func cancellingAfterHeadersStopsTheBody() async {
        let (started, startedSignal) = AsyncStream<Void>.makeStream()
        let (stopped, stopSignal) = AsyncStream<Void>.makeStream()
        let session = stub(.stream(Data([32]), startedSignal), stopped: stopSignal)
        defer { session.invalidateAndCancel() }
        let task = Task {
            try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CloudModels.Failure.cancelled) { try await task.value }
        var events = stopped.makeAsyncIterator()
        #expect(await events.next() != nil)
    }

    private func expectFailure(_ reply: Reply, _ failure: CloudModels.Failure) async {
        let session = stub(reply)
        defer { session.invalidateAndCancel() }
        await #expect(throws: failure) {
            try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        }
    }

    private func stub(_ reply: Reply, stopped: AsyncStream<Void>.Continuation? = nil) -> URLSession {
        Stub.state.withLock {
            $0 = (reply, [], stopped)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }

    private enum Reply: Sendable {
        case http(Int, String), error(URLError.Code), pending(AsyncStream<Void>.Continuation)
        case stream(Data, AsyncStream<Void>.Continuation? = nil)
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        static let state = Mutex<(reply: Reply, requests: [URLRequest], stopped: AsyncStream<Void>.Continuation?)>(
            (.error(.unknown), [], nil))
        private let stopSignal = Mutex<AsyncStream<Void>.Continuation?>(nil)

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let (reply, stopped) = Self.state.withLock {
                $0.requests.append(request)
                return ($0.reply, $0.stopped)
            }
            stopSignal.withLock { $0 = stopped }
            switch reply {
            case .http(let status, let body):
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            case .error(let error):
                client?.urlProtocol(self, didFailWithError: URLError(error))
            case .pending(let signal):
                signal.yield(())
                signal.finish()
            case .stream(let data, let signal):
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                signal?.yield(())
                signal?.finish()
            }
        }

        override func stopLoading() {
            let signal = stopSignal.withLock { $0 }
            signal?.yield(())
            signal?.finish()
        }
    }
}

/// A real 302 with a reachable target that would return a successful model list.
private final class RedirectHost: Sendable {
    let listener: NWListener
    let requests = Mutex<[String]>([])
    private let queue = DispatchQueue(label: "CloudModelsTests.RedirectHost")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.receive(connection, headers: Data())
        }
    }

    func start() async throws -> UInt16 {
        listener.start(queue: queue)
        for _ in 0..<200 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw URLError(.cannotConnectToHost)
    }

    private func receive(_ connection: NWConnection, headers: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, end, error in
            guard error == nil, let data, headers.count < 16_384 else { connection.cancel(); return }
            let incoming = headers + data
            let request = String(decoding: incoming, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                if end { connection.cancel() } else { receive(connection, headers: incoming) }
                return
            }
            requests.withLock { $0.append(request) }
            let response: String
            if request.hasPrefix("GET /v1/models ") {
                response = "HTTP/1.1 302 Found\r\nLocation: /redirect-target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            } else {
                let body = #"{"data":[{"id":"redirect-target"}]}"#
                response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            }
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
