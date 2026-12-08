import Foundation
import Testing
@testable import OpenVoice

struct HostAddressTests {
    @Test func listenAndRESTAddresses() {
        #expect(HostAddress.listenURL(AppSettings.hostURL).absoluteString == "ws://127.0.0.1:8765/v1/listen")
        #expect(HostAddress.httpURL(AppSettings.hostURL).absoluteString == "http://127.0.0.1:8765")
        let secure = URL(string: "https://voice.example.com")!
        #expect(HostAddress.listenURL(secure).absoluteString == "wss://voice.example.com/v1/listen")
    }
}
