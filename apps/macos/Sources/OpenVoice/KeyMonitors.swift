import AppKit
import Carbon.HIToolbox

/// The modifier keys a hotkey can be. Only modifiers: they are seen through
/// `.flagsChanged`, which needs no key-down of its own, and a tap on one
/// types nothing into the focused app.
enum HotkeyOption: String, CaseIterable, Identifiable {
    case leftOption, leftCommand, leftControl, leftShift
    case rightOption, rightCommand, rightControl, rightShift

    var id: String { rawValue }

    @MainActor var displayName: String {
        switch self {
        case .leftOption: return tr("Left Option (⌥)", "左 Option (⌥)")
        case .leftCommand: return tr("Left Command (⌘)", "左 Command (⌘)")
        case .leftControl: return tr("Left Control (⌃)", "左 Control (⌃)")
        case .leftShift: return tr("Left Shift (⇧)", "左 Shift (⇧)")
        case .rightOption: return tr("Right Option (⌥)", "右 Option (⌥)")
        case .rightCommand: return tr("Right Command (⌘)", "右 Command (⌘)")
        case .rightControl: return tr("Right Control (⌃)", "右 Control (⌃)")
        case .rightShift: return tr("Right Shift (⇧)", "右 Shift (⇧)")
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .leftOption: return UInt16(kVK_Option)
        case .leftCommand: return UInt16(kVK_Command)
        case .leftControl: return UInt16(kVK_Control)
        case .leftShift: return UInt16(kVK_Shift)
        case .rightOption: return UInt16(kVK_RightOption)
        case .rightCommand: return UInt16(kVK_RightCommand)
        case .rightControl: return UInt16(kVK_RightControl)
        case .rightShift: return UInt16(kVK_RightShift)
        }
    }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .leftOption, .rightOption: return .option
        case .leftCommand, .rightCommand: return .command
        case .leftControl, .rightControl: return .control
        case .leftShift, .rightShift: return .shift
        }
    }
}

/// Calls `onTap` when the modifier key is tapped on its own, in any app:
/// pressed and released within half a second, with no other key, modifier
/// or click in between. So ⌥2 (™), ⌥-click or ⌘C, which use the same key,
/// don't count. Global key monitoring needs Accessibility or Input
/// Monitoring permission; without it macOS silently delivers nothing.
@MainActor
final class HotkeyMonitor {
    /// Held longer than this, it is a hold, not a tap.
    private static let maxTapDuration: TimeInterval = 0.5

    private let option: HotkeyOption
    private let onTap: () -> Void
    /// When the key went down, while nothing else has happened since.
    private var pressedAt: TimeInterval?
    private var monitors: [Any] = []

    init(option: HotkeyOption, onTap: @escaping () -> Void) {
        self.option = option
        self.onTap = onTap
        // AppKit calls global monitors on the main thread.
        if let flags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleFlags(event) }
        }) {
            monitors.append(flags)
        }
        // Any key or click while the modifier is down makes it a shortcut.
        let others: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if let other = NSEvent.addGlobalMonitorForEvents(matching: others, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pressedAt = nil }
        }) {
            monitors.append(other)
        }
    }

    func invalidate() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func handleFlags(_ event: NSEvent) {
        guard event.keyCode == option.keyCode else {
            pressedAt = nil  // another modifier: a combination such as ⌥⇧
            return
        }
        let held = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if held.contains(option.modifierFlag) {
            // Down: a tap only if no other modifier is already held.
            pressedAt = held == option.modifierFlag ? event.timestamp : nil
        } else if let pressedAt {
            self.pressedAt = nil
            if event.timestamp - pressedAt <= Self.maxTapDuration { onTap() }
        }
    }
}

/// Calls `onPress` when Esc goes down, whichever app is focused. It only
/// observes: Esc still reaches the focused app.
@MainActor
final class EscapeKeyMonitor {
    private let onPress: () -> Void
    private var monitors: [Any] = []

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        // The global monitor sees other apps' events; the local one, OpenVoice's own.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    func invalidate() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) && !event.isARepeat { onPress() }
    }
}
