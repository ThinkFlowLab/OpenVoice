import AppKit
import SwiftUI

/// "语音历史" tab — every past transcribe/translate result, newest first,
/// persisted by HistoryStore so it survives an app restart.
struct HistoryView: View {
    @ObservedObject private var store = HistoryStore.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tr("Click an entry to expand or collapse it; use the copy icon to copy it to the clipboard.",
                        "点击一条记录可展开或折叠；点击复制图标可复制到剪贴板。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("Clear", "清空"), role: .destructive) { store.clear() }
                    .disabled(store.entries.isEmpty)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)

            if store.entries.isEmpty {
                ContentUnavailableView(
                    tr("No history yet", "暂无历史记录"),
                    systemImage: "clock.arrow.circlepath",
                    description: Text(tr("Transcribe or translate something and it'll show up here.", "转写或翻译后，结果会出现在这里。"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.entries) { entry in
                    HistoryRow(entry: entry)
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 480, minHeight: 360)
    }
}

private struct HistoryRow: View {
    let entry: TranscriptEntry
    @State private var isExpanded = false
    /// Briefly true right after a successful copy, to swap the icon to a
    /// checkmark — the copy itself is silent (NSPasteboard has no
    /// success/failure callback), so this is just visual confirmation that
    /// the click registered, not a check that the copy actually worked.
    @State private var justCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: entry.mode.iconName)
                    .foregroundStyle(.secondary)
                Text(entry.mode.label)
                Text(entry.date, style: .date) + Text(" ") + Text(entry.date, style: .time)
                if let speakerLabel = entry.speakerLabel {
                    Text("· \(speakerLabel)")
                }
                Spacer()
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .foregroundStyle(.tertiary)
                Button {
                    copyToClipboard()
                } label: {
                    if justCopied {
                        Label(tr("Copied", "已复制"), systemImage: "checkmark")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.green)
                    } else {
                        Image(systemName: "doc.on.doc")
                    }
                }
                .buttonStyle(.plain)
                .help(tr("Copy to clipboard", "复制到剪贴板"))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            Text(entry.text)
                .font(.body)
                .lineLimit(isExpanded ? nil : 2)
                .textSelection(.enabled)
            if let translated = entry.translatedText, !translated.isEmpty {
                Text("→ \(translated)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 2)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                isExpanded.toggle()
            }
        }
    }

    private func copyToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(entry.translatedText ?? entry.text, forType: .string)
        withAnimation(.easeInOut(duration: 0.1)) {
            justCopied = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            withAnimation(.easeInOut(duration: 0.2)) {
                justCopied = false
            }
        }
    }
}
