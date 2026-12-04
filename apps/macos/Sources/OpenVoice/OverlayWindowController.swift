import AppKit
import SwiftUI

/// A small always-on-top, click-through HUD that mirrors the dictation
/// loop's state in real time (Listening → Transcribing → result text, with
/// the translation if any) — shown near the bottom of the screen so the
/// user doesn't have to open the menu bar dropdown to see what was heard.
///
/// Pasting at the cursor (TextInjector) happens independently of this —
/// this window is purely visual feedback, and is deliberately
/// `ignoresMouseEvents` + never activated/made key, so it can never steal
/// focus from whatever app the user is dictating into.
@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    /// Height is clamped to this even if the content (e.g. a long Agent
    /// answer) would fit a taller fitting size — keeps the HUD from ever
    /// growing enormous; OverlayContentView's per-case lineLimits are
    /// chosen to rarely actually hit this ceiling.
    private static let maxHeight: CGFloat = 420
    private static let minHeight: CGFloat = 100

    private let state = OverlayState()
    private var window: NSWindow?
    private var hostingView: NSHostingView<OverlayContentView>?
    private var hideTask: Task<Void, Never>?

    private init() {}

    func show(_ content: OverlayContent, mode: DictationMode? = nil, autoHideAfter: TimeInterval? = nil) {
        hideTask?.cancel()
        state.content = content
        if let mode {
            state.mode = mode
        }

        let window = window ?? makeWindow()
        self.window = window
        window.orderFrontRegardless()

        // Deferred one tick: state just changed above, and SwiftUI hasn't
        // re-laid-out hostingView in response yet — fittingSize would still
        // reflect the *previous* content if read synchronously here.
        Task { @MainActor [weak self] in
            self?.resizeToFitContent()
        }

        if let autoHideAfter {
            hideTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(autoHideAfter * 1_000_000_000))
                if !Task.isCancelled {
                    self?.hide()
                }
            }
        }
    }

    func hide() {
        hideTask?.cancel()
        window?.orderOut(nil)
        state.mode = nil
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingView(rootView: OverlayContentView(state: state))
        self.hostingView = hosting
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.contentView = hosting
        // A reasonable starting size/position so the very first show() has
        // something on screen before resizeToFitContent's deferred
        // measurement lands a tick later — avoids a one-frame flash at the
        // zero-sized default contentRect.
        apply(size: NSSize(width: OverlayContentView.width, height: Self.minHeight), to: window)
        return window
    }

    /// Measures hostingView's natural height for the current content (its
    /// width is fixed — see OverlayContentView.width — so only height
    /// varies) and resizes/repositions the window to match, clamped to
    /// [minHeight, maxHeight]. Anchored at a fixed bottom edge, so growing
    /// taller extends upward rather than off the bottom of the screen.
    private func resizeToFitContent() {
        guard let window, let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingHeight = hostingView.fittingSize.height
        let height = min(max(fittingHeight, Self.minHeight), Self.maxHeight)
        apply(size: NSSize(width: OverlayContentView.width, height: height), to: window)
    }

    private func apply(size: NSSize, to window: NSWindow) {
        guard let screen = NSScreen.main else { return }
        window.setContentSize(size)
        let screenFrame = screen.visibleFrame
        let origin = NSPoint(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.minY + 90
        )
        window.setFrameOrigin(origin)
    }
}
