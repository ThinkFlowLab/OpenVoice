import Foundation
import Testing
@testable import OpenVoice

struct HostAddressTests {
    @Test func loopbackHosts() throws {
        for text in ["http://127.0.0.1:8765", "http://localhost:8765", "ws://[::1]:8765", "http://127.0.0.2"] {
            let url = try #require(HostAddress.parse(text), "\(text)")
            #expect(HostAddress.isLoopback(url), "\(text)")
        }
        let listen = HostAddress.listenURL(try #require(HostAddress.parse("http://127.0.0.1:8765")))
        #expect(listen.absoluteString == "ws://127.0.0.1:8765/v1/listen")
    }

    @Test func remoteSecureHostKeepsTLS() throws {
        for text in ["https://voice.example.com", "wss://voice.example.com"] {
            let url = try #require(HostAddress.parse(text), "\(text)")
            #expect(!HostAddress.isLoopback(url))
            #expect(HostAddress.isSecure(url))
            #expect(HostAddress.listenURL(url).absoluteString == "wss://voice.example.com/v1/listen")
            #expect(HostAddress.httpURL(url).absoluteString == "https://voice.example.com")
        }
        let plain = try #require(HostAddress.parse("http://192.168.1.20:8765"))
        #expect(!HostAddress.isLoopback(plain))
        #expect(HostAddress.listenURL(plain).absoluteString == "ws://192.168.1.20:8765/v1/listen")
    }

    @Test func unsupportedOrMalformedIsRejected() {
        for text in ["ftp://127.0.0.1:8765", "file:///tmp/host", "127.0.0.1:8765", "http://", "not a url", ""] {
            #expect(HostAddress.parse(text) == nil, "\(text)")
        }
    }
}
