import AppKit
import SwiftUI

/// A floating card near the bottom of the screen that shows what dictation
/// is doing: listening, the sentence as it is spoken, the pasted result,
/// or an error. It never becomes key or activates OpenVoice, so it never
/// takes focus from the app being dictated into; while the session is
/// listening it takes clicks on its Stop button, and otherwise ignores the mouse.
@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    private static let distanceFromBottom: CGFloat = 90
    private static let maxCardHeight: CGFloat = 420

    private let state = OverlayState()
    private var window: NSWindow?
    private var hostingView: NSHostingView<OverlayView>?
    private var flash: Task<Void, Never>?

    private init() {}

    /// The running session's mode, shown in the card's header.
    var mode: DictationMode? {
        get { state.mode }
        set { state.mode = newValue }
    }

    /// What the card's Stop button does.
    var onStop: (@MainActor () -> Void)? {
        get { state.onStop }
        set { state.onStop = newValue }
    }

    /// Whether the card offers Stop: while the session is listening, whatever
    /// the card shows. Only then does it take clicks.
    var canStop: Bool {
        get { state.canStop }
        set {
            state.canStop = newValue
            if !newValue { state.stoppingIn = nil }
            window?.ignoresMouseEvents = !newValue
        }
    }

    /// Seconds until a silent session stops by itself, shown next to Stop.
    var stoppingIn: Int? {
        get { state.stoppingIn }
        set { state.stoppingIn = newValue }
    }

    /// Whether a flash (see `flash`) is still on screen.
    var isFlashing: Bool { flash != nil }

    func show(_ content: OverlayContent) {
        flash?.cancel()
        flash = nil
        present(content)
    }

    /// Shows `content` for `seconds`, then whatever `next` returns at that
    /// moment, or hides the card if it returns nil. A later show() or
    /// flash() replaces it.
    func flash(_ content: OverlayContent, for seconds: Double, then next: @escaping @MainActor () -> OverlayContent?) {
        show(content)
        flash = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.flash = nil
            if let content = next() { self.present(content) } else { self.window?.orderOut(nil) }
        }
    }

    func hide() {
        flash?.cancel()
        flash = nil
        window?.orderOut(nil)
    }

    private func present(_ content: OverlayContent) {
        state.content = content
        let window = window ?? makeWindow()
        self.window = window
        window.ignoresMouseEvents = !state.canStop
        fit(window)
        window.orderFrontRegardless()
        // SwiftUI may lay out the new content only on the next turn of the
        // run loop; measure again then.
        Task { @MainActor [weak self] in
            if let self, let window = self.window { self.fit(window) }
        }
    }

    private func makeWindow() -> NSWindow {
        let hostingView = FirstClickHostingView(rootView: OverlayView(state: state))
        self.hostingView = hostingView
        let window = CardPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        // The card draws its own rounded shadow; the system one would trace
        // the window's rectangle instead.
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.contentView = hostingView
        return window
    }

    /// Sizes the window to the card's height for the current content and
    /// places the card centered, a fixed distance above the Dock.
    private func fit(_ window: NSWindow) {
        guard let hostingView, let screen = NSScreen.main else { return }
        hostingView.layoutSubtreeIfNeeded()
        let margin = OverlayView.shadowMargin
        let height = min(hostingView.fittingSize.height, Self.maxCardHeight + 2 * margin)
        let frame = screen.visibleFrame
        window.setFrame(NSRect(x: frame.midX - OverlayView.windowWidth / 2,
                               y: frame.minY + Self.distanceFromBottom - margin,
                               width: OverlayView.windowWidth,
                               height: height),
                        display: true)
    }
}

/// A panel that is clicked without becoming key or activating OpenVoice,
/// so the app being dictated into stays in front.
private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click, so the Stop button works without OpenVoice being active.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
