import AppKit
import SwiftUI

/// The History tab: every pasted sentence, newest first, kept by History so
/// it survives a restart.
struct HistoryView: View {
    @ObservedObject private var history = History.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var query = ""

    var body: some View {
        let shown = History.matching(history.entries, query)
        VStack(alignment: .leading, spacing: 0) {
            // The switch first, as a card: whether anything is kept at all.
            HStack(spacing: 12) {
                Image(systemName: settings.keepHistory ? "clock.arrow.circlepath" : "clock.badge.xmark")
                    .font(.title2)
                    .foregroundStyle(settings.keepHistory ? Color.accentColor : Color.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Keep history", "保存历史记录"))
                        .font(.body.weight(.medium))
                    Text(tr("On this Mac only, not in Time Machine backups. Turning it off deletes what was kept.",
                            "只保存在本机，不进入 Time Machine 备份。关闭后会删除已保存的记录。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("", isOn: $settings.keepHistory)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    // Off means nothing kept: what was kept goes too.
                    .onChange(of: settings.keepHistory) { _, keep in
                        if !keep { history.clear() }
                    }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)

            if !history.entries.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(tr("Search", "搜索"), text: $query)
                        .textFieldStyle(.roundedBorder)
                    Button(tr("Clear", "清空"), role: .destructive) { history.clear() }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
                HStack {
                    Text(tr("Click an entry to expand it; copy it to paste it again, or delete it.",
                            "点击一条记录可展开；复制后可再次粘贴，也可以删除。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            if history.entries.isEmpty && !settings.keepHistory {
                ContentUnavailableView(
                    tr("History is off", "历史记录已关闭"),
                    systemImage: "clock.arrow.circlepath",
                    description: Text(tr("Turn on Keep history to see what you dictate here.", "打开「保存历史记录」后，听写内容会出现在这里。"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if history.entries.isEmpty {
                ContentUnavailableView(
                    tr("No history yet", "暂无历史记录"),
                    systemImage: "clock.arrow.circlepath",
                    description: Text(tr("Transcribe, translate or ask Agent something and it'll show up here.", "转写、翻译或向 Agent 提问后，结果会出现在这里。"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown) { entry in
                    HistoryRow(entry: entry)
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 480, minHeight: 360)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    @State private var isExpanded = false
    /// Briefly true after a copy, to swap the icon for "Copied": the copy
    /// itself is silent, so this shows the click registered.
    @State private var justCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: (entry.mode ?? .transcribe).iconName)
                    .foregroundStyle(.secondary)
                Text((entry.mode ?? .transcribe).label)
                Text(entry.date, style: .date) + Text(" ") + Text(entry.date, style: .time)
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
                Button {
                    History.shared.remove(entry.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .help(tr("Delete", "删除"))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            Text(entry.text)
                .font(.body)
                .lineLimit(isExpanded ? nil : 2)
                .textSelection(.enabled)
            if let output = entry.output, !output.isEmpty {
                Text("→ \(output)")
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
        pasteboard.setString(entry.output ?? entry.text, forType: .string)
        withAnimation(.easeInOut(duration: 0.1)) {
            justCopied = true
        }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeInOut(duration: 0.2)) {
                justCopied = false
            }
        }
    }
}
