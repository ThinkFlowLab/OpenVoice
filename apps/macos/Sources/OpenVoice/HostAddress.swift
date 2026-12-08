import Foundation

/// The Host URL setting: which addresses are accepted, where the app then
/// connects, and whether the host is on this Mac.
enum HostAddress {
    private static let schemes: Set<String> = ["http", "https", "ws", "wss"]

    /// The text as a host URL: http, https, ws or wss, with a host name.
    /// nil for anything else.
    static func parse(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              schemes.contains(scheme), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// https and wss → wss://…/v1/listen; http and ws → ws://…/v1/listen.
    static func listenURL(_ base: URL) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.scheme = isSecure(base) ? "wss" : "ws"
        return (components.url ?? base).appendingPathComponent("v1/listen")
    }

    /// The same host over HTTP, for its REST routes: wss → https, ws → http.
    static func httpURL(_ base: URL) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.scheme = isSecure(base) ? "https" : "http"
        return components.url ?? base
    }

    static func isSecure(_ url: URL) -> Bool {
        ["https", "wss"].contains(url.scheme?.lowercased())
    }

    /// Whether the host is this Mac: localhost, 127.x.x.x or ::1. Audio sent
    /// to it never leaves the device.
    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        return host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }
}
