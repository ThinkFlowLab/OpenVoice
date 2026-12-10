import SwiftUI

/// The Notes & tools tab: notes folders Agent answers from, and the tools it
/// may use. Changes reach the built-in host at once (NotesAndTools).
struct NotesAndToolsView: View {
    @ObservedObject private var model = NotesAndTools.shared
    @ObservedObject private var supervisor = HostSupervisor.shared

    var body: some View {
        Form {
            if supervisor.state == .external {
                Section {
                    Text(tr("The host wasn't started by this app, so these settings don't reach it. Start it with OPENVOICE_NOTES, OPENVOICE_TOOLS and OPENVOICE_MCP instead (see the README).",
                            "Host 不是由本应用启动的，这些设置不会作用于它。请改用 OPENVOICE_NOTES、OPENVOICE_TOOLS 和 OPENVOICE_MCP 启动它（见 README）。"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            notes
            tools
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 360)
        .task {
            // Indexing runs in the host: check on it while the tab is open.
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var notes: some View {
        Section(tr("Notes", "笔记")) {
            Toggle(tr("Answer from my notes", "根据我的笔记回答"), isOn: $model.notesOn)
            Text(tr("Agent answers from Markdown and text notes in these folders, and dictation keeps the names in them spelled right. They are read and indexed on this Mac and never changed.",
                    "Agent 会根据这些文件夹中的 Markdown 和文本笔记作答，听写也会正确拼写其中的名称。笔记只在本机读取和索引，不会被修改。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.notesOn {
                ForEach(model.folders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "folder")
                        Text((folder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            model.folders.removeAll { $0 == folder }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(tr("Remove this folder", "移除此文件夹"))
                    }
                }
                Button(tr("Add Folder…", "添加文件夹…")) { model.addFolders() }
                    .disabled(model.folders.count >= NotesAndTools.maxFolders)
                Toggle(tr("Use them for answers", "用于回答"), isOn: $model.notesForAnswers)
                Toggle(tr("Use their names for dictation spelling", "用其中的名称校正听写拼写"), isOn: $model.notesForDictation)
                notesStatus
            }
        }
    }

    /// The notes model and the index, as far as the host says.
    @ViewBuilder private var notesStatus: some View {
        if model.folders.isEmpty {
            Text(tr("Add a folder to start.", "添加一个文件夹即可开始。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if supervisor.states[.embed] == .notDownloaded || supervisor.states[.embed] == .downloading {
            Text(tr("Notes need the notes model (1.2 GB): download it in the Model tab.",
                    "笔记功能需要笔记模型（1.2 GB）：请在「模型」标签页下载。"))
                .font(.caption)
                .foregroundStyle(.orange)
        } else if supervisor.states[.embed] == .starting {
            HStack {
                ProgressView().controlSize(.small)
                Text(tr("Loading the notes model, then indexing…", "正在加载笔记模型，随后开始索引…"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if let notes = model.capabilities?.notes, notes.enabled {
            HStack {
                Text(indexLine(notes))
                    .font(.caption)
                    .foregroundStyle(notes.indexing == "failed" ? .red : .secondary)
                Spacer()
                Button(tr("Check Now", "立即检查")) { Task { await model.reindex() } }
            }
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text(tr("Starting…", "正在启动…")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func indexLine(_ notes: NotesAndTools.Capabilities.Notes) -> String {
        let counts = tr("\(notes.files ?? 0) notes, \(notes.passages ?? 0) passages",
                        "\(notes.files ?? 0) 篇笔记，\(notes.passages ?? 0) 个段落")
            + ((notes.skipped ?? 0) > 0 ? tr(", \(notes.skipped ?? 0) skipped (too large or too many)",
                                             "，跳过 \(notes.skipped ?? 0) 个（过大或过多）") : "")
        switch notes.indexing {
        case "indexing": return tr("Indexing… ", "正在索引… ") + counts
        case "failed": return tr("Indexing failed: the notes model didn't answer. It will try again.",
                                 "索引失败：笔记模型没有响应，稍后会重试。")
        default: return counts
        }
    }

    private var tools: some View {
        Section(tr("Tools", "工具")) {
            Toggle(tr("Web lookups (weather, Wikipedia)", "网络查询（天气、维基百科）"), isOn: $model.webLookups)
            Text(tr("Your question leaves this Mac for wttr.in or Wikipedia. Never offered when you edit selected text or an answer uses your notes.",
                    "你的问题会发送到本机之外的 wttr.in 或维基百科。编辑选中文字或回答用到你的笔记时不会使用。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(tr("Mac actions", "Mac 操作"), isOn: $model.macActions)
            Text(tr("The time, your Shortcuts, opening a web page and adding reminders. Anything that changes something asks you first.",
                    "时间、运行快捷指令、打开网页和添加提醒事项。会改动内容的操作都会先询问你。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text(tr("Your own MCP servers", "你自己的 MCP 服务器"))
                Spacer()
                Button(tr("Edit Servers File…", "编辑服务器文件…")) { model.editServers() }
                Button(tr("Reload", "重新加载")) { model.reloadServers() }
            }
            Text(tr("In the common mcpServers format (see docs/reference.md). Reload after editing: the host restarts with them.",
                    "使用通用的 mcpServers 格式（见 docs/reference.md）。编辑后点击「重新加载」，Host 会带着它们重新启动。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if supervisor.restartPending {
                Text(tr("Applies when the current session ends: the host restarts then.",
                        "当前会话结束后生效：届时主机会重启。"))
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error = model.serversError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if let mcp = model.capabilities?.tools?.mcp, !mcp.isEmpty {
                Text(tr("Tools the host offers: ", "Host 提供的工具：") + mcp.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
