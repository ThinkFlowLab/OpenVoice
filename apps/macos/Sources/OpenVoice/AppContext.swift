import AppKit

/// Where dictated text will go, sent as `options.context` so the host can
/// pick the clean-up style (docs/reference.md, "App-aware styles"): the
/// focused app's bundle id, and `field_kind: search` when a search field has
/// focus. Read when a session starts, for the whole session.
enum AppContext {
    @MainActor static func current() -> [String: String] {
        let front = NSWorkspace.shared.frontmostApplication
        let subrole = front.flatMap { TextInjector.focused(kAXSubroleAttribute, of: $0.processIdentifier) }
        return fields(bundleID: front?.bundleIdentifier, subrole: subrole)
    }

    nonisolated static func fields(bundleID: String?, subrole: String?) -> [String: String] {
        // In OpenVoice's own window there is no target app to describe.
        guard let bundleID, bundleID != "dev.openvoice.app" else { return [:] }
        var fields = ["app_id": bundleID]
        if subrole == "AXSearchField" { fields["field_kind"] = "search" }
        return fields
    }
}
