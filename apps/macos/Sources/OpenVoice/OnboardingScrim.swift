import AppKit

/// Dims OpenVoice's own windows while the onboarding walkthrough is modal: one
/// borderless, semi-transparent overlay per window given to `show`, sized to
/// that window's frame and ordered directly above it, so only those windows
/// (never the desktop or other apps) look dimmed and stop taking clicks.
///
/// `show` is meant to be called repeatedly (OnboardingView does so on the same
/// timer it already polls Permissions on) with the current set of windows to
/// dim, not just once: it diffs against the overlays already up, so a window
/// opened after onboarding started (e.g. Agent or Translate from the Demo
/// stage) gets covered on the next tick, one that closed loses its overlay,
/// and the rest track the target's current frame instead of a stale one.
/// Only currently-visible targets count — a reference to a window that was
/// since closed (KnownWindows.settings can be one; AppKit doesn't always
/// deallocate a closed SwiftUI-scene window) is filtered out, same as
/// AgentChat/TranslateLog's own `visibleWindow`.
@MainActor
final class OnboardingScrim: ObservableObject {
    static let shared = OnboardingScrim()

    @Published private(set) var isActive = false
    private var overlays: [ObjectIdentifier: NSWindow] = [:]

    private init() {}

    func show(dimming targets: [NSWindow]) {
        isActive = true
        let visible = targets.filter(\.isVisible)
        let current = Set(visible.map(ObjectIdentifier.init))
        for id in overlays.keys where !current.contains(id) {
            overlays[id]?.orderOut(nil)
            overlays.removeValue(forKey: id)
        }
        for target in visible {
            let id = ObjectIdentifier(target)
            let overlay: NSWindow
            if let existing = overlays[id] {
                overlay = existing
                overlay.setFrame(target.frame, display: true)
            } else {
                overlay = NSWindow(contentRect: target.frame, styleMask: [.borderless],
                                    backing: .buffered, defer: false)
                overlay.isOpaque = false
                overlay.backgroundColor = NSColor.black.withAlphaComponent(0.35)
                overlay.hasShadow = false
                overlay.ignoresMouseEvents = false
                // Not .canJoinAllSpaces: the target lives on one Space, and an
                // overlay that joins all of them would still show there once
                // the user switches away — a dark rectangle over nothing.
                overlay.collectionBehavior = [.stationary, .fullScreenAuxiliary]
                overlays[id] = overlay
            }
            overlay.level = target.level
            overlay.order(.above, relativeTo: target.windowNumber)
        }
    }

    func hide() {
        overlays.values.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        isActive = false
    }
}
