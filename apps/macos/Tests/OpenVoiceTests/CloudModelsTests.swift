import Foundation
import Synchronization
import Testing
@testable import OpenVoice

@Suite(.serialized)
struct CloudModelsTests {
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

    @Test func rejectsRedirectsBeforeFollowingTheirTarget() async throws {
        let original = try #require(URL(string: "https://api.example.com/v1/models"))
        let target = try #require(URL(string: "https://other.example.com/v1/models"))
        let response = try #require(HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil,
                                                  headerFields: ["Location": target.absoluteString]))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: original)
        var redirected = URLRequest(url: target)
        redirected.setValue("Bearer draft-key", forHTTPHeaderField: "Authorization")
        let request = await CloudModels.RejectRedirects().urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: redirected)
        #expect(request == nil)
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

    private func expectFailure(_ reply: Reply, _ failure: CloudModels.Failure) async {
        let session = stub(reply)
        defer { session.invalidateAndCancel() }
        await #expect(throws: failure) {
            try await CloudModels.discover(url: "https://api.example.com", key: "", session: session)
        }
    }

    private func stub(_ reply: Reply) -> URLSession {
        Stub.state.withLock {
            $0 = (reply, [])
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }

    private enum Reply: Sendable {
        case http(Int, String), error(URLError.Code), pending(AsyncStream<Void>.Continuation)
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        static let state = Mutex<(reply: Reply, requests: [URLRequest])>((.error(.unknown), []))

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let reply = Self.state.withLock {
                $0.requests.append(request)
                return $0.reply
            }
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
            }
        }

        override func stopLoading() {}
    }
}
