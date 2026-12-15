import AppKit

/// Dims OpenVoice's own windows while the onboarding walkthrough is modal: one
/// borderless, semi-transparent overlay per window given to `show`, sized to
/// that window's frame and ordered directly above it, so only those windows
/// (never the desktop or other apps) look dimmed and stop taking clicks.
@MainActor
final class OnboardingScrim: ObservableObject {
    static let shared = OnboardingScrim()

    @Published private(set) var isActive = false
    private var overlays: [NSWindow] = []

    private init() {}

    func show(dimming targets: [NSWindow]) {
        hide()
        isActive = true
        for target in targets {
            let overlay = NSWindow(contentRect: target.frame, styleMask: [.borderless],
                                    backing: .buffered, defer: false)
            overlay.isOpaque = false
            overlay.backgroundColor = NSColor.black.withAlphaComponent(0.35)
            overlay.hasShadow = false
            overlay.ignoresMouseEvents = false
            overlay.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            overlay.level = target.level
            overlays.append(overlay)
            overlay.order(.above, relativeTo: target.windowNumber)
        }
    }

    func hide() {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        isActive = false
    }
}
