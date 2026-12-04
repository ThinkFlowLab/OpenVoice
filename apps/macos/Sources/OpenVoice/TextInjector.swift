import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// v1's text-injection shortcut: clipboard + simulated Cmd+V, restoring
/// whatever was on the clipboard before. This is the same fallback the
/// design doc describes for when a real Accessibility-based insertion
/// fails — for v1 it's just the primary (and only) path, skipping the
/// AXUIElement focus/verify step for now. Matches what Voxt does for its
/// own paste mechanism, per the architecture research in chat.
///
/// Needs Accessibility permission (System Settings > Privacy & Security >
/// Accessibility) to post synthetic key events system-wide.
final class TextInjector {
    func paste(_ text: String) {
        // AXIsProcessTrusted() reflects what macOS actually enforces right
        // now; the Accessibility toggle can show as "on" in System Settings
        // for a stale ad-hoc-signed build and still not apply to this one,
        // since re-signing with `codesign --sign -` changes the app's
        // identity hash each rebuild. Logging this makes that failure mode
        // visible instead of a silent no-op paste.
        let trusted = AXIsProcessTrusted()
        print("[OpenVoice] TextInjector.paste: AXIsProcessTrusted=\(trusted), frontmostApp=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        if !trusted {
            print("[OpenVoice] WARNING: not trusted for Accessibility — the synthetic Cmd+V below will likely be dropped. Re-grant in System Settings > Privacy & Security > Accessibility (remove OpenVoice from the list and re-add it if it's already checked).")
        }

        let pasteboard = NSPasteboard.general
        let previousContents = pasteboard.string(forType: .string)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        simulateCommandV()

        guard let previousContents else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            pasteboard.clearContents()
            pasteboard.setString(previousContents, forType: .string)
        }
    }

    private func simulateCommandV() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            print("[OpenVoice] TextInjector: CGEventSource(stateID:) returned nil")
            return
        }
        let vKeyCode = CGKeyCode(kVK_ANSI_V)

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        keyDown?.flags = .maskCommand
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        keyUp?.flags = .maskCommand

        if keyDown == nil || keyUp == nil {
            print("[OpenVoice] TextInjector: CGEvent(keyboardEventSource:) returned nil (keyDown=\(keyDown != nil), keyUp=\(keyUp != nil))")
        }

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}
