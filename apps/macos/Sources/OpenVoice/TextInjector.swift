import AppKit
import Carbon.HIToolbox
import os

/// Puts text at the cursor of whatever app is focused: copies it to the
/// clipboard and posts ⌘V, then puts back what the clipboard held. Posting
/// key events needs Accessibility permission; without it macOS drops them.
///
/// Both writes stay on this Mac (no Universal Clipboard) and are marked
/// transient, so clipboard-history apps skip them (nspasteboard.org).
@MainActor
final class TextInjector {
    private let log = Logger(subsystem: "dev.openvoice.app", category: "paste")
    /// What the clipboard held before a run of pastes, put back a second
    /// after the last one.
    private var saved: [NSPasteboardItem] = []
    /// The clipboard's changeCount right after our last paste, while its
    /// restore is pending.
    private var pastedChangeCount: Int?
    private var restore: Task<Void, Never>?
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    func paste(_ text: String) {
        if !AXIsProcessTrusted() {
            log.warning("Not trusted for Accessibility: macOS will drop the ⌘V")
        }
        let pasteboard = NSPasteboard.general
        // A sentence pasted before the last one's restore finds our own text
        // on the clipboard: keep what was there before the first.
        if pasteboard.changeCount != pastedChangeCount {
            saved = Self.contents(of: pasteboard)
        }
        restore?.cancel()
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: Self.transient)
        let ours = pasteboard.changeCount
        pastedChangeCount = ours
        postCommandV()

        // Restore after the target app has read the clipboard, unless
        // something else was copied in the meantime.
        restore = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            pastedChangeCount = nil
            let previous = saved
            saved = []
            guard pasteboard.changeCount == ours else { return }
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            // An empty clipboard is put back empty.
            if let first = previous.first {
                first.setData(Data(), forType: Self.transient)
                pasteboard.writeObjects(previous)
            }
        }
    }

    /// Everything the pasteboard holds, ready to be written back: every
    /// item with all its types (text, rich text, images, files…), copied out
    /// first, since the items stop being readable once the pasteboard is
    /// cleared. Plus the types only the pasteboard as a whole lists, which go
    /// with the first item: Finder's own reference to copied files is one,
    /// and without it Finder pastes the files' names as a text clipping.
    private static func contents(of pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        let items: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        if let first = items.first {
            let known = Set(items.flatMap(\.types))
            // dyn.* and CorePasteboardFlavorType names are the system's own
            // translations of the other types; it makes them again.
            for type in pasteboard.types ?? [] where !known.contains(type)
                && !type.rawValue.hasPrefix("dyn.") && !type.rawValue.hasPrefix("CorePasteboardFlavorType") {
                if let data = pasteboard.data(forType: type) { first.setData(data, forType: type) }
            }
        }
        return items
    }

    private func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}
