import AppKit
import Carbon.HIToolbox

/// What a key, a modifier or a click means while a hotkey is being recorded.
struct HotkeyCapture {
    enum Outcome: Equatable { case nothing, cancel, refuse, choose(HotkeyOption) }

    /// A modifier that went down with nothing else held: a tap if it comes up alone.
    private var pressed: UInt16?

    mutating func flags(keyCode: UInt16, held: NSEvent.ModifierFlags) -> Outcome {
        let held = held.intersection([.shift, .control, .option, .command, .function])
        defer { if held.isEmpty { pressed = nil } }
        guard let tap = HotkeyOption.allCases.first(where: { $0.keyCode == keyCode }) else {
            pressed = nil
            return .nothing
        }
        if held == tap.modifierFlag {
            pressed = keyCode
            return .nothing
        }
        if held.isEmpty, pressed == keyCode { return .choose(tap) }
        pressed = nil
        return .nothing
    }

    /// A key: a shortcut, Esc to cancel, or refused. Any key ends a modifier tap, refused or not.
    /// Fn held with a key (Fn+A, Fn+←) is refused: the system or the app in front has that
    /// combination. An F key stays recordable: on keyboards where F5 alone is a media key,
    /// Fn+F5 is how F5 arrives.
    mutating func key(keyCode: UInt16, held: NSEvent.ModifierFlags, name: String) -> Outcome {
        pressed = nil
        let held = held.intersection([.shift, .control, .option, .command, .function])
        if keyCode == UInt16(kVK_Escape), held.isDisjoint(with: [.shift, .control, .option, .command]) { return .cancel }
        if held == .function, !HotkeyOption.isFunctionKey(keyCode) { return .refuse }
        return HotkeyOption.shortcut(keyCode: keyCode, modifiers: held.subtracting(.function), key: name)
            .map { .choose($0) } ?? .refuse
    }

    /// A click, or a shortcut the system took before the app saw its key: the modifier held isn't a tap.
    mutating func other() { pressed = nil }
}

/// Records a new hotkey for one mode at a time, for Settings. While it records, pressing a hotkey doesn't
/// start dictation (HotkeyMonitor.suspended); it ends on a choice, Esc, a click on its field again, another
/// field starting, the window losing focus, or Use hotkeys changing (DictationController.watchKeys).
@MainActor
final class HotkeyRecorder: ObservableObject {
    static let shared = HotkeyRecorder()

    @Published private(set) var recording: DictationMode?
    /// Why the last key pressed for `mode` wasn't taken.
    @Published private(set) var problem: (mode: DictationMode, text: String)?
    /// Hotkeys the system refused to register: Settings says so beside them.
    @Published var unavailable: Set<HotkeyOption> = []

    private var capture = HotkeyCapture()
    private var current: HotkeyOption?
    private var others: [String: HotkeyOption] = [:]
    private var save: ((HotkeyOption) -> Void)?
    /// A standard command pressed once: pressing it again takes it.
    private var confirming: HotkeyOption?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// `others`: the other modes' hotkeys, by mode name, since one key can't start two modes.
    func start(_ mode: DictationMode, current: HotkeyOption, others: [String: HotkeyOption],
               save: @escaping (HotkeyOption) -> Void) {
        end()
        recording = mode
        problem = nil
        self.current = current
        self.others = others
        self.save = save
        HotkeyMonitor.suspended = true
        // Seen before the window handles them. Keys are swallowed (Space doesn't press the button again);
        // clicks go through, so another field's button still works.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown,
                                                              .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event.type == .keyDown || event.type == .flagsChanged ? nil : event
        }
        observers = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end() }
            }
        }
    }

    func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        recording = nil
        capture = HotkeyCapture()
        confirming = nil
        save = nil
        HotkeyMonitor.suspended = false
    }

    /// A registered shortcut was pressed while recording: the system kept its key from the recorder.
    func heard(_ option: HotkeyOption) {
        capture.other()
        apply(.choose(option))
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged: apply(capture.flags(keyCode: event.keyCode, held: event.modifierFlags))
        case .keyDown where !event.isARepeat:
            apply(capture.key(keyCode: event.keyCode, held: event.modifierFlags, name: HotkeyOption.keyName(event)))
        case .keyDown: break
        default: capture.other()
        }
    }

    private func apply(_ outcome: HotkeyCapture.Outcome) {
        guard let mode = recording else { return }
        switch outcome {
        case .nothing:
            break
        case .cancel:
            end()
        case .refuse:
            problem = (mode, tr("Add ⌘, ⌥ or ⌃, or use an F key, so the key still types.",
                                "请加上 ⌘、⌥ 或 ⌃，或使用 F 键，这样该键仍可正常输入。"))
        case .choose(let option):
            choose(option, for: mode)
        }
    }

    private func choose(_ option: HotkeyOption, for mode: DictationMode) {
        let name = option.displayName
        if option == current { return end() }
        if let other = others.first(where: { $0.value == option }) {
            problem = (mode, tr("\(other.key) already uses \(name).", "“\(other.key)”已在使用 \(name)。"))
            return end()
        }
        if option.isTaken(by: HotkeyOption.systemShortcuts()) {
            problem = (mode, tr("macOS already uses \(name) (System Settings → Keyboard → Keyboard Shortcuts). Choose another.",
                                "macOS 已在使用 \(name)（系统设置 → 键盘 → 键盘快捷键）。请换一个。"))
            return end()
        }
        // The system acts on the Fn/Globe key itself, so it can't be a hotkey until "Press 🌐
        // key to" is Do Nothing (#278).
        if option == .fn {
            let action = GlobeAction.system()
            if action.conflicts {
                problem = (mode, action.conflictText)
                return end()
            }
        }
        if option.isStandardCommand, confirming != option {
            confirming = option
            problem = (mode, tr("\(name) is a command in every app, and would stop working there. Press it again to use it anyway.",
                                "\(name) 是所有应用通用的命令，设为热键后它在其他应用中将失效。再按一次即可仍然使用。"))
            return
        }
        let save = self.save
        problem = nil
        end()
        save?(option)
    }
}
