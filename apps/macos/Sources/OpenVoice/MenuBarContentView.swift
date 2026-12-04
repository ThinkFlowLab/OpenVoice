import SwiftUI

struct MenuBarContentView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var historyStore = HistoryStore.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("OpenVoice")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)

                statusView
            }
            .padding([.horizontal, .top])
            .padding(.bottom, 8)

            // The history list can grow arbitrarily long, and this whole
            // view sits inside a fixed-size MenuBarExtra popover — without
            // a ScrollView + capped height here, a long "Recent" list pushes
            // the Settings/Quit buttons below the popover's edge and they
            // get silently clipped instead of just scrolling into view.
            if !historyStore.entries.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(tr("Recent", "最近记录"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(historyStore.entries.prefix(5)) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.text)
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let translated = entry.translatedText, !translated.isEmpty {
                                    Text("→ \(translated)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 180)
            }

            Divider()

            // Plain, full-width rows instead of default bordered Buttons —
            // "Settings…" and "Quit OpenVoice" are different lengths, so
            // bordered buttons hugging their own text came out as two
            // differently-sized pills that didn't line up with each other.
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(title: tr("Settings…", "设置…")) {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
                MenuRow(title: tr("Quit OpenVoice", "退出 OpenVoice")) {
                    NSApplication.shared.terminate(nil)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(width: 320)
    }

    /// One row per hotkey when idle — an icon + mode name on the left, the
    /// physical key shown as a small badge on the right (like a native
    /// menu's keyboard-shortcut hint), rather than plain "key Mode" text at
    /// headline size x3, which read as a dense, undifferentiated block.
    /// Every other status is a single headline-weight line, since those
    /// describe one thing actively happening, not three independent
    /// hotkeys sitting idle.
    @ViewBuilder
    private var statusView: some View {
        switch controller.status {
        case .idle:
            VStack(alignment: .leading, spacing: 6) {
                hotkeyRow(mode: .transcribe, key: settings.transcribeHotkeyOption.displayName)
                hotkeyRow(mode: .translate, key: settings.translateHotkeyOption.displayName)
                hotkeyRow(mode: .respond, key: settings.respondHotkeyOption.displayName)
            }
        case .listening:
            Text(tr("Listening… (tap the hotkey again to stop)", "正在聆听…（再按一次热键可停止）"))
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
        case .transcribing:
            Text(tr("Transcribing…", "正在识别…"))
                .font(.headline)
        case .error(let message):
            Text(tr("Error: ", "出错：") + message)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.red)
        }
    }

    private func hotkeyRow(mode: DictationMode, key: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: mode.iconName)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(mode.label)
                .font(.callout)
            Spacer()
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
        }
    }
}

/// A full-width, flat menu-item-style row — used instead of a bordered
/// Button so every row in the dropdown's action list is the same width
/// (hugging the popover's width, not its own label) and lines up with
/// its neighbors regardless of how long its title is.
///
/// Padding/background/contentShape all live *inside* the Button's label
/// closure, not chained on after .buttonStyle(.plain) — chaining them on
/// the outside is what made this not respond to clicks at all inside the
/// MenuBarExtra popover (the background/contentShape apparently ended up
/// hit-testing above the button rather than being part of it).
private struct MenuRow: View {
    let title: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Matches the header/"Recent" sections' default
                // .padding(.horizontal) above, so every row's text starts
                // at the same left edge.
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
