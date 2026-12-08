import Foundation

/// Where the app connects on a host: its listen WebSocket and REST routes.
enum HostAddress {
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
}
