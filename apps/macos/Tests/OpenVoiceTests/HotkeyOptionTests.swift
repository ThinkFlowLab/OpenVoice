import AppKit
import Carbon.HIToolbox
import Testing
@testable import OpenVoice

@MainActor
struct HotkeyOptionTests {
    /// Keys saved before shortcuts existed still read back as the same modifier tap.
    @Test func aSavedModifierTapStillReads() {
        #expect(HotkeyOption(rawValue: "leftOption") == .leftOption)
        #expect(HotkeyOption.leftOption.rawValue == "leftOption")
        #expect(HotkeyOption.leftOption.isModifierTap)
        #expect(HotkeyOption.allCases.count == 9)
    }

    /// The Fn/Globe tap: saved by name, shown like the other taps, and kept
    /// last in `allCases` so defaults saved before it existed keep their order.
    @Test func theFnTapIsSavedShownAndLast() {
        #expect(HotkeyOption(rawValue: "fn") == .fn)
        #expect(HotkeyOption.fn.isModifierTap)
        #expect(HotkeyOption.fn.modifierFlag == .function)
        #expect(HotkeyOption.fn.displayName.contains("Fn"))
        #expect(HotkeyOption.allCases.last == .fn)
    }

    @Test func aShortcutIsSavedAndShownLikeOtherMacApps() throws {
        let shortcut = try #require(HotkeyOption.shortcut(keyCode: UInt16(kVK_Space), modifiers: [.option], key: "Space"))
        #expect(!shortcut.isModifierTap)
        #expect(HotkeyOption(rawValue: shortcut.rawValue) == shortcut)
        #expect(shortcut.displayName == "⌥Space")
        let three = try #require(HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_D), modifiers: [.shift, .control], key: "D"))
        #expect(three.displayName == "⌃⇧D")
    }

    /// A key that would also stop typing it is refused: a plain letter, or Shift and a letter.
    @Test func aShortcutNeedsCommandOptionOrControlUnlessItIsAFunctionKey() {
        #expect(HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [], key: "A") == nil)
        #expect(HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.shift], key: "A") == nil)
        #expect(HotkeyOption.shortcut(keyCode: UInt16(kVK_F5), modifiers: [], key: "F5") != nil)
        #expect(HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command], key: "A") != nil)
    }

    @Test func aDamagedSavedValueIsIgnored() {
        #expect(HotkeyOption(rawValue: "shortcut:x") == nil)
        #expect(HotkeyOption(rawValue: "middleOption") == nil)
    }
}

@MainActor
struct HotkeyRecordingTests {
    private let optionSpace = HotkeyOption.shortcut(keyCode: UInt16(kVK_Space), modifiers: [.option], key: "Space")!

    /// The key's name depends on the keyboard layout; the hotkey is the key code and modifiers.
    @Test func theSameKeysUnderAnotherLayoutAreTheSameHotkey() {
        let qwerty = HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.control], key: "Q")
        let azerty = HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.control], key: "A")
        #expect(qwerty == azerty)
        #expect(Set([qwerty, azerty]).count == 1)
    }

    @Test func standardCommandsAreRecognized() {
        #expect(HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_C), modifiers: [.command], key: "C")!.isStandardCommand)
        #expect(HotkeyOption.shortcut(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift], key: "Z")!.isStandardCommand)
        #expect(!optionSpace.isStandardCommand)
        #expect(!HotkeyOption.leftCommand.isStandardCommand)
    }

    /// macOS registers ⌘Space for anyone, though Spotlight has it: its own shortcuts are checked instead.
    @Test func aShortcutMacOSUsesIsFound() {
        let commandSpace = HotkeyOption.shortcut(keyCode: UInt16(kVK_Space), modifiers: [.command], key: "Space")!
        let system = [(keyCode: kVK_Space, carbonModifiers: UInt32(cmdKey) | 0x80_0000)]  // other bits ignored
        #expect(commandSpace.isTaken(by: system))
        #expect(!optionSpace.isTaken(by: system))
        #expect(!HotkeyOption.leftCommand.isTaken(by: system))
    }

    /// ⇧A is refused, and releasing Shift afterwards doesn't record Left Shift.
    @Test func aRefusedKeyDoesntLeaveItsModifierAsATap() {
        var capture = HotkeyCapture()
        #expect(capture.flags(keyCode: UInt16(kVK_Shift), held: [.shift]) == .nothing)
        #expect(capture.key(keyCode: UInt16(kVK_ANSI_A), held: [.shift], name: "A") == .refuse)
        #expect(capture.flags(keyCode: UInt16(kVK_Shift), held: []) == .nothing)
    }

    /// A shortcut the system took before the key reached the app: the modifier's release isn't a tap.
    @Test func aShortcutTakenBeforeTheAppSawItIsntATap() {
        var capture = HotkeyCapture()
        _ = capture.flags(keyCode: UInt16(kVK_Option), held: [.option])
        capture.other()
        #expect(capture.flags(keyCode: UInt16(kVK_Option), held: []) == .nothing)
    }

    @Test func aModifierOnItsOwnIsATap() {
        var capture = HotkeyCapture()
        _ = capture.flags(keyCode: UInt16(kVK_RightOption), held: [.option])
        #expect(capture.flags(keyCode: UInt16(kVK_RightOption), held: []) == .choose(.rightOption))
        #expect(capture.key(keyCode: UInt16(kVK_Escape), held: [], name: "") == .cancel)
    }

    /// Fn tapped on its own records the Fn tap (#278).
    @Test func aFnTapOnItsOwnIsRecorded() {
        var capture = HotkeyCapture()
        #expect(capture.flags(keyCode: UInt16(kVK_Function), held: [.function]) == .nothing)
        #expect(capture.flags(keyCode: UInt16(kVK_Function), held: []) == .choose(.fn))
    }

    /// Fn with another modifier, key or click records nothing: the system or
    /// the app in front has that combination. An F key stays recordable, since
    /// on keyboards where F5 alone is a media key, Fn+F5 is how F5 arrives.
    @Test func aFnCombinationRecordsNothing() {
        var capture = HotkeyCapture()
        _ = capture.flags(keyCode: UInt16(kVK_Function), held: [.function])
        #expect(capture.flags(keyCode: UInt16(kVK_Option), held: [.option, .function]) == .nothing)
        #expect(capture.key(keyCode: UInt16(kVK_ANSI_A), held: [.function], name: "A") == .refuse)
        #expect(capture.key(keyCode: UInt16(kVK_LeftArrow), held: [.function], name: "←") == .refuse)
        let f5 = HotkeyOption.shortcut(keyCode: UInt16(kVK_F5), modifiers: [], key: "F5")!
        #expect(capture.key(keyCode: UInt16(kVK_F5), held: [.function], name: "F5") == .choose(f5))
        #expect(capture.flags(keyCode: UInt16(kVK_Function), held: []) == .nothing)
    }

    /// The undocumented global preference's values, read conservatively:
    /// never set is the system default, and anything unknown counts as taken.
    @Test func theGlobeActionIsReadConservatively() {
        #expect(GlobeAction.of(fnUsageType: nil) == .emojiPicker)
        #expect(GlobeAction.of(fnUsageType: 0) == .emojiPicker)
        #expect(GlobeAction.of(fnUsageType: 1) == .inputSource)
        #expect(GlobeAction.of(fnUsageType: 2) == .dictationPressTwice)
        #expect(GlobeAction.of(fnUsageType: 3) == .dictationHold)
        #expect(GlobeAction.of(fnUsageType: 4) == .doNothing)
        #expect(GlobeAction.of(fnUsageType: 5) == .unknown)
        #expect(!GlobeAction.doNothing.conflicts)
        for taken: GlobeAction in [.emojiPicker, .inputSource, .dictationPressTwice, .dictationHold, .unknown] {
            #expect(taken.conflicts)
        }
    }

    /// One field records at a time, and ending it lets the hotkeys work again.
    @Test func startingAnotherFieldEndsTheFirst() {
        let recorder = HotkeyRecorder.shared
        recorder.start(.transcribe, current: .leftOption, others: [:]) { _ in }
        recorder.start(.translate, current: .leftCommand, others: [:]) { _ in }
        #expect(recorder.recording == .translate)
        #expect(HotkeyMonitor.suspended)
        recorder.end()
        #expect(recorder.recording == nil)
        #expect(!HotkeyMonitor.suspended)
    }
}
