import AppKit
import Carbon.HIToolbox

/// Tap-to-toggle via a single modifier key (configurable in Settings):
/// `onTap` fires once each time the key is pressed down. What a tap does
/// (start a hands-free session, stop one) is entirely up to the caller —
/// this class only reports key-down transitions.
///
/// Only pure modifier keys (Option/Command/Control/Shift, either side) work
/// here: they have no keyDown/keyUp of their own, so this watches
/// `.flagsChanged` globally and tracks that modifier flag's transitions for
/// the specific key code selected.
///
/// Needs "Input Monitoring" permission (System Settings > Privacy &
/// Security > Input Monitoring) to receive global `.flagsChanged` events at
/// all — macOS will prompt automatically the first time this runs, but the
/// user has to flip the toggle and may need to relaunch the app afterward.
final class HotkeyManager {
    private let option: HotkeyOption
    private let onTap: () -> Void
    private var isPressed = false
    private var monitor: Any?

    init(option: HotkeyOption, onTap: @escaping () -> Void) {
        self.option = option
        self.onTap = onTap
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handle(event)
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode == option.keyCode else { return }

        let pressed = event.modifierFlags.contains(option.modifierFlag)
        if pressed && !isPressed {
            isPressed = true
            onTap()
        } else if !pressed && isPressed {
            isPressed = false
        }
    }
}

/// The set of modifier keys that can be bound as the push-to-talk hotkey.
/// Deliberately limited to modifiers (not e.g. F-keys) because the
/// `.flagsChanged` detection approach above only works for keys with no
/// keyDown/keyUp of their own.
enum HotkeyOption: String, CaseIterable, Identifiable {
    case rightOption, rightCommand, rightControl, rightShift
    case leftOption, leftCommand, leftControl, leftShift

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rightOption: return tr("Right Option (⌥)", "右 Option (⌥)")
        case .rightCommand: return tr("Right Command (⌘)", "右 Command (⌘)")
        case .rightControl: return tr("Right Control (⌃)", "右 Control (⌃)")
        case .rightShift: return tr("Right Shift (⇧)", "右 Shift (⇧)")
        case .leftOption: return tr("Left Option (⌥)", "左 Option (⌥)")
        case .leftCommand: return tr("Left Command (⌘)", "左 Command (⌘)")
        case .leftControl: return tr("Left Control (⌃)", "左 Control (⌃)")
        case .leftShift: return tr("Left Shift (⇧)", "左 Shift (⇧)")
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return UInt16(kVK_RightOption)
        case .rightCommand: return UInt16(kVK_RightCommand)
        case .rightControl: return UInt16(kVK_RightControl)
        case .rightShift: return UInt16(kVK_RightShift)
        case .leftOption: return UInt16(kVK_Option)
        case .leftCommand: return UInt16(kVK_Command)
        case .leftControl: return UInt16(kVK_Control)
        case .leftShift: return UInt16(kVK_Shift)
        }
    }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .rightOption, .leftOption: return .option
        case .rightCommand, .leftCommand: return .command
        case .rightControl, .leftControl: return .control
        case .rightShift, .leftShift: return .shift
        }
    }
}
