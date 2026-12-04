import AppKit
import SwiftUI

/// One question/answer exchange in the Agent chat window.
struct AgentTurn: Identifiable {
    let id = UUID()
    let date = Date()
    let question: String
    let answer: String
    let speakerLabel: String?
}

@MainActor
final class AgentChatState: ObservableObject {
    @Published var turns: [AgentTurn] = []
    /// Live, in-progress text for the question currently being heard —
    /// a draft row shown below the committed turns, cleared once its
    /// answer lands as a real AgentTurn (or the session ends without one).
    @Published var liveQuestion = ""
    /// Whether the host is still working on an answer for what was just
    /// heard — shown as a lightweight "thinking" row under the draft.
    @Published var isThinking = false
    /// True for the whole hands-free Agent session, from the hotkey tap
    /// that starts it to the one that ends it (or a connection error) —
    /// drives the "Listening…" row shown whenever nothing's being said
    /// and no answer is pending, so the window gives *some* sign of life
    /// immediately on the hotkey tap instead of staying on its empty
    /// placeholder until the first partial transcript arrives ~0.6s later.
    @Published var isSessionActive = false
}

/// A real, persistent window for Agent (the host's "respond" mode)
/// conversations. Unlike OverlayWindowController's transient HUD (used for
/// Transcribe/Translate — one state at a time, auto-hides after a few
/// seconds), this keeps every turn on screen, appending new ones instead
/// of replacing, across as many hands-free Agent sessions as the user
/// starts in this run of the app — it's never cleared automatically, only
/// by the window's own Clear button.
@MainActor
final class AgentChatWindowController: NSObject, NSWindowDelegate {
    static let shared = AgentChatWindowController()

    let state = AgentChatState()
    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        window.orderFrontRegardless()
    }

    /// Call when a hands-free Agent session starts (the hotkey tap that
    /// begins it) — shows the window and starts the "Listening…" row.
    func sessionDidStart() {
        show()
        state.isSessionActive = true
        state.liveQuestion = ""
        state.isThinking = false
    }

    /// Call when the session fully ends (the host's "done" event, or a
    /// connection error) — stops the "Listening…" row. The window itself
    /// stays open with whatever turns it has; only Clear empties those.
    func sessionDidEnd() {
        state.isSessionActive = false
        state.liveQuestion = ""
        state.isThinking = false
    }

    /// Appends a finished exchange and clears whatever draft/thinking
    /// state was tracking it.
    func addTurn(question: String, answer: String, speakerLabel: String?) {
        state.liveQuestion = ""
        state.isThinking = false
        state.turns.append(AgentTurn(question: question, answer: answer, speakerLabel: speakerLabel))
    }

    func setLiveQuestion(_ text: String) {
        state.liveQuestion = text
    }

    func setThinking(_ thinking: Bool) {
        state.isThinking = thinking
    }

    private func clear() {
        state.turns.removeAll()
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingView(rootView: AgentChatView(state: state, onClear: { [weak self] in self?.clear() }))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "OpenVoice — " + tr("Agent", "Agent")
        window.contentView = hosting
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.maxX - 460, y: frame.minY + 80))
        }
        return window
    }

    /// The titlebar's close button just hides the window rather than
    /// destroying it — the conversation (state.turns) is kept, so the next
    /// Agent session's `show()` brings the same transcript back.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

private struct AgentChatView: View {
    @ObservedObject var state: AgentChatState
    let onClear: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // The window's own title bar already says "OpenVoice — Agent",
            // but matches the small brand row the other two modes' overlay
            // HUD shows, for consistency across all three.
            HStack(spacing: 4) {
                BrandIconView(size: 12)
                Text("OpenVoice · \(DictationMode.respond.label)")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding([.horizontal, .top], 16)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if state.turns.isEmpty && state.liveQuestion.isEmpty && !state.isThinking && !state.isSessionActive {
                            Text(tr("Tap the Agent hotkey and ask something — each exchange will appear here and stay, instead of fading away.",
                                    "按一下 Agent 热键开始提问——每一轮对话都会留在这里，不会消失。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                        }
                        ForEach(state.turns) { turn in
                            AgentTurnRow(turn: turn)
                                .id(turn.id)
                        }
                        if !state.liveQuestion.isEmpty || state.isThinking {
                            AgentDraftRow(question: state.liveQuestion, isThinking: state.isThinking)
                        } else if state.isSessionActive {
                            HStack(spacing: 8) {
                                Image(systemName: "mic.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text(tr("Listening…", "正在聆听…"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(16)
                }
                .onChange(of: state.turns.count) { _, _ in scrollToBottom(proxy) }
                .onChange(of: state.liveQuestion) { _, _ in scrollToBottom(proxy) }
                .onChange(of: state.isThinking) { _, _ in scrollToBottom(proxy) }
                .onChange(of: state.isSessionActive) { _, _ in scrollToBottom(proxy) }
            }
            Divider()
            HStack {
                Text(tr("\(state.turns.count) exchanges this run", "本次运行 \(state.turns.count) 轮对话"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("Clear", "清空"), role: .destructive, action: onClear)
                    .disabled(state.turns.isEmpty)
            }
            .padding(10)
        }
        .frame(minWidth: 360, minHeight: 300)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.15)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }
}

private struct AgentTurnRow: View {
    let turn: AgentTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let speakerLabel = turn.speakerLabel {
                    Text(speakerLabel)
                }
                Text(turn.date, style: .time)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(turn.question)
                    .font(.body)
                    .textSelection(.enabled)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 16)
                Text(turn.answer)
                    .font(.body)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentDraftRow: View {
    let question: String
    let isThinking: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !question.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "person.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(question)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
            if isThinking {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 16)
                    Text(tr("Thinking…", "思考中…"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
