import SwiftUI

/// Reaches a SwiftUI view's backing NSWindow, for the handful of things
/// SwiftUI doesn't expose itself (the window's title, registering with
/// KnownWindows). `viewDidMoveToWindow` fires exactly when AppKit
/// attaches (or detaches, window == nil then) the view to a window — unlike
/// a one-shot `DispatchQueue.main.async` in `makeNSView`, it doesn't depend
/// on the view already being attached at that moment, so it still runs even
/// when SwiftUI inserts the view a layout pass or two later.
struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.configure = configure
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ConfiguringView: NSView {
        var configure: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { configure?(window) }
        }
    }
}

/// OpenVoice's own windows that aren't otherwise reachable by name: the
/// "settings" and "onboarding" scenes (MainWindowView, OnboardingView)
/// register themselves here via WindowAccessor — settings for
/// OnboardingView's focus-guarding, and both for the menu's disabled state
/// while onboarding is open. Agent and Translate already expose theirs
/// directly (AgentChat.visibleWindow, TranslateLog.visibleWindow) since those
/// controllers create their NSWindow themselves.
@MainActor
final class KnownWindows {
    static let shared = KnownWindows()
    weak var settings: NSWindow?
    weak var onboarding: NSWindow?
    private init() {}
}
