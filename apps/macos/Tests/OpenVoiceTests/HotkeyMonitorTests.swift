import AppKit
import Carbon.HIToolbox
import Testing
@testable import OpenVoice

struct HotkeyMonitorTests {
    @Test func onlyAShortPressWithNothingElseIsATap() {
        // Pressed for 0.2 s; the last other key went down 5 s ago: a tap.
        #expect(HotkeyMonitor.isTap(heldFor: 0.2, sinceOtherInput: 5))
        // ⌘C: C went down 0.1 s ago, while ⌘ was held for 0.2 s.
        #expect(!HotkeyMonitor.isTap(heldFor: 0.2, sinceOtherInput: 0.1))
        // Held too long.
        #expect(!HotkeyMonitor.isTap(heldFor: 0.8, sinceOtherInput: 5))
    }
}

struct TextInjectorTests {
    @Test func scopedAccessChecksOnlyTheDestinationWithoutPrompting() {
        func trusted(_ options: CFDictionary?) -> Bool {
            guard let options else { return true }  // global trust alone would allow both apps
            let values = options as NSDictionary
            return values.count == 1 && values["AXTrustedCheckOptionTargetBundleIdentifier"] as? String == "com.apple.TextEdit"
        }
        #expect(Permissions.canPaste(into: "com.apple.TextEdit", scoped: true, canPost: true, trusted: trusted))
        #expect(!Permissions.canPaste(into: "com.apple.Safari", scoped: true, canPost: true, trusted: trusted))
        #expect(!Permissions.canPaste(into: nil, scoped: true, canPost: true, trusted: trusted))
        #expect(!Permissions.canPaste(into: "com.apple.TextEdit", scoped: true, canPost: false, trusted: trusted))
        #expect(Permissions.canPaste(into: nil, scoped: false, canPost: true, trusted: trusted))
        #expect(!Permissions.canPaste(into: nil, scoped: false, canPost: true, trusted: { _ in false }))
    }

    @MainActor @Test func revokingAccessCopiesTheWholeSentenceWithoutDeletingOrRestoring() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let injector = TextInjector()
        var allowed = true
        var keys: [CGKeyCode] = []
        func insert() -> Bool {
            injector.paste(", and left.", deleting: 1, fallback: "And left.", to: board,
                           canSend: { allowed }, send: { key, flags in
                keys.append(key)
                if key == CGKeyCode(kVK_ANSI_V) { #expect(flags == .maskCommand) }
            })
        }
        #expect(insert())
        #expect(keys == [CGKeyCode(kVK_Delete), CGKeyCode(kVK_ANSI_V)])
        #expect(board.string(forType: .string) == ", and left.")
        allowed = false
        keys.removeAll()
        #expect(!insert())
        #expect(!insert())
        #expect(keys.isEmpty)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(board.string(forType: .string) == "And left.")
    }

    @Test func finderGetsAPasteOnlyInATextField() {
        // The desktop or a Finder window: Finder would save the text as a clipping file.
        #expect(!TextInjector.pastes(into: "com.apple.finder", focusedRole: nil))
        #expect(!TextInjector.pastes(into: "com.apple.finder", focusedRole: "AXList"))
        // Renaming a file, or Finder's search field.
        #expect(TextInjector.pastes(into: "com.apple.finder", focusedRole: "AXTextField"))
        // Any other app, whatever it reports (many editors report nothing useful).
        #expect(TextInjector.pastes(into: "com.apple.TextEdit", focusedRole: "AXTextArea"))
        #expect(TextInjector.pastes(into: "com.microsoft.VSCode", focusedRole: nil))
        #expect(TextInjector.pastes(into: nil, focusedRole: nil))
    }
}
