import AppKit
import Carbon.HIToolbox

/// Esc-key monitor covering both cases: the *global* monitor only ever
/// sees events sent to *other* apps (e.g. while dictating into some other
/// app, which is the common case), so a *local* monitor is also needed for
/// when OpenVoice's own window happens to be focused instead — the Agent
/// chat window is a real, focusable window, unlike the passive overlay
/// HUD, so this isn't just a theoretical gap. Calls `onPress` once per
/// real key-down (ignores auto-repeat while held) either way.
///
/// The global monitor is a passive observer — it never consumes the
/// event, so Esc still reaches whatever other app is actually focused
/// (e.g. to cancel a dialog there) exactly as it would without this
/// running. The local monitor returns the event unmodified for the same
/// reason: if OpenVoice's own window wants Esc for something else (e.g. a
/// future dialog's Cancel), this doesn't swallow it first.
///
/// Needs "Input Monitoring" permission for the global half, same as
/// HotkeyManager; the local half needs no special permission (it's our
/// own app's own events).
final class EscapeKeyMonitor {
    private let onPress: () -> Void
    private var globalMonitor: Any?
    private var localMonitor: Any?

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    deinit {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode == UInt16(kVK_Escape), !event.isARepeat else { return }
        onPress()
    }
}
