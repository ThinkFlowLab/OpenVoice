import AppKit
import Carbon.HIToolbox

/// Global Esc-key monitor: calls `onPress` once per real key-down (ignores
/// auto-repeat while held). A passive observer — NSEvent's global monitor
/// never consumes the event, so Esc still reaches whatever app is actually
/// focused (e.g. to cancel a dialog there) exactly as it would without this
/// running. Used to give Esc a second job: stop whichever hands-free
/// session (Transcribe/Translate/Agent) is currently listening, alongside
/// tapping the same hotkey again.
///
/// Needs "Input Monitoring" permission, same as HotkeyManager.
final class EscapeKeyMonitor {
    private let onPress: () -> Void
    private var monitor: Any?

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode == UInt16(kVK_Escape), !event.isARepeat else { return }
        onPress()
    }
}
