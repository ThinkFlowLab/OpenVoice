import Combine
import Foundation

/// Transcription, translation and agent (the host's "respond" mode) are
/// three separate features — same speech input, different hotkey,
/// different handling of the response. All three stream through the
/// local host's /v1/listen.
enum DictationMode: String, Codable {
    case transcribe
    case translate
    /// The host's and the API's name for this is "respond" (see
    /// HostListenSession/options.mode) — kept as the raw value here since
    /// that's what's on the wire and in persisted UserDefaults keys, but
    /// shown to the user as "Agent" everywhere (see `label` below).
    case respond

    /// Shown in the overlay (OverlayContentView) so it's clear at a glance
    /// which hotkey's session is running.
    var label: String {
        switch self {
        case .transcribe: return tr("Transcribe", "转写")
        case .translate: return tr("Translate", "翻译")
        case .respond: return tr("Agent", "Agent")
        }
    }

    /// Shared with HistoryView's row icons and the menu bar dropdown's
    /// hotkey list, so the same mode always reads the same icon everywhere.
    var iconName: String {
        switch self {
        case .transcribe: return "waveform"
        case .translate: return "character.bubble"
        case .respond: return "sparkles"
        }
    }
}

/// Owns the whole hands-free dictation loop for all three hotkeys: tap the
/// hotkey to start listening, keep talking across as many sentences as you
/// like (the host's own Silero VAD finds each one automatically on a
/// pause, pastes it, and keeps listening for the next), tap the same
/// hotkey again to stop the whole session. This is the one object the UI
/// observes.
@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var status: DictationStatus = .idle

    private let injector = TextInjector()
    private var transcribeHotkey: HotkeyManager?
    private var translateHotkey: HotkeyManager?
    private var respondHotkey: HotkeyManager?
    /// A second way to stop whichever hands-free session is running,
    /// alongside tapping the same hotkey again — same effect either way
    /// (stopHostListening). Always active, not configurable, since Esc
    /// doing nothing while nothing's listening is harmless.
    private var escapeMonitor: EscapeKeyMonitor?

    /// Which mode's hands-free session is running, across however many
    /// utterances it ends up containing — nil when nothing is listening.
    /// Unlike `status` (which only describes the moment), this stays set
    /// for the whole session, including while a just-finished utterance
    /// is still being transcribed in the background.
    private var handsFreeMode: DictationMode?
    private var settingsSubscription: AnyCancellable?

    private var listenSession: HostListenSession?
    private var pcmStreamer: PCMStreamer?
    private var noSpeechTimer: Timer?
    /// True while a just-pasted result is still on screen — so the "done"
    /// event that follows the session's last utterance doesn't cut its
    /// flash short (see handleListenEvent's .final/.done cases).
    private var pendingResultFlash = false

    init() {
        rebuildHotkeyManagers()
        escapeMonitor = EscapeKeyMonitor { [weak self] in
            guard let self, let mode = self.handsFreeMode else { return }
            self.stopHostListening(mode: mode)
        }
        // Any hotkey can change any time the Settings window is open;
        // rebuild all three managers so a new key takes effect without an
        // app restart.
        settingsSubscription = Publishers.Merge3(
            AppSettings.shared.$transcribeHotkeyOption.dropFirst().map { _ in () },
            AppSettings.shared.$translateHotkeyOption.dropFirst().map { _ in () },
            AppSettings.shared.$respondHotkeyOption.dropFirst().map { _ in () }
        )
        .sink { [weak self] _ in self?.rebuildHotkeyManagers() }
    }

    private func rebuildHotkeyManagers() {
        print("[OpenVoice] rebuildHotkeyManagers: transcribe=\(AppSettings.shared.transcribeHotkeyOption.rawValue), translate=\(AppSettings.shared.translateHotkeyOption.rawValue), respond=\(AppSettings.shared.respondHotkeyOption.rawValue)")
        transcribeHotkey = HotkeyManager(
            option: AppSettings.shared.transcribeHotkeyOption,
            onTap: { [weak self] in self?.toggleHandsFree(mode: .transcribe) }
        )
        translateHotkey = HotkeyManager(
            option: AppSettings.shared.translateHotkeyOption,
            onTap: { [weak self] in self?.toggleHandsFree(mode: .translate) }
        )
        respondHotkey = HotkeyManager(
            option: AppSettings.shared.respondHotkeyOption,
            onTap: { [weak self] in self?.toggleHandsFree(mode: .respond) }
        )
    }

    var statusSymbolName: String {
        switch status {
        case .idle: return "mic"
        case .listening: return "mic.fill"
        case .transcribing: return "waveform"
        case .error: return "exclamationmark.triangle"
        }
    }

    /// Tap the hotkey to start a hands-free session, tap the same one
    /// again to stop it. A tap on a *different* hotkey while a session is
    /// already running is ignored — only one session at a time.
    private func toggleHandsFree(mode: DictationMode) {
        print("[OpenVoice] \(mode) hotkey tapped, handsFreeMode=\(String(describing: handsFreeMode))")
        if handsFreeMode == mode {
            stopHostListening(mode: mode)
        } else if handsFreeMode == nil {
            startHostListening(mode: mode)
        }
    }

    private func startHostListening(mode: DictationMode) {
        handsFreeMode = mode
        status = .listening
        pendingResultFlash = false
        let targetLanguage = mode == .translate ? AppSettings.shared.targetLanguage : nil
        let session = HostListenSession(mode: mode, targetLanguage: targetLanguage) { [weak self] event in
            Task { @MainActor in self?.handleListenEvent(event, mode: mode) }
        }
        listenSession = session
        let streamer = PCMStreamer()
        do {
            try streamer.start { [weak session] data in
                session?.sendAudio(data)
            }
            pcmStreamer = streamer
            if mode == .respond {
                AgentChatWindowController.shared.sessionDidStart()
            } else {
                OverlayWindowController.shared.show(.listening, mode: mode)
            }
            scheduleNoSpeechTimeout(mode: mode)
        } catch {
            print("[OpenVoice] PCMStreamer.start() failed: \(error)")
            listenSession = nil
            handsFreeMode = nil
            status = .error(error.localizedDescription)
            OverlayWindowController.shared.hide()
        }
    }

    /// Ends the whole session: stop capturing right away, but keep the
    /// WebSocket open until the host confirms (the "done" event) so a
    /// sentence that was still being spoken when the hotkey was tapped
    /// again still gets flushed, transcribed and pasted instead of
    /// discarded.
    private func stopHostListening(mode: DictationMode) {
        handsFreeMode = nil
        noSpeechTimer?.invalidate()
        noSpeechTimer = nil
        pcmStreamer?.stop()
        pcmStreamer = nil
        status = .transcribing
        if mode == .respond {
            AgentChatWindowController.shared.setThinking(true)
        } else {
            OverlayWindowController.shared.show(.transcribing, mode: mode)
        }
        listenSession?.stop()
    }

    /// Give up and end the whole session if nothing is said for this long
    /// — rescheduled after every utterance too, so a long silent gap
    /// between sentences ends the session the same way an initial silence
    /// would.
    private func scheduleNoSpeechTimeout(mode: DictationMode) {
        noSpeechTimer?.invalidate()
        noSpeechTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.handsFreeMode == mode, self.listenSession != nil else { return }
                self.stopHostListening(mode: mode)
            }
        }
    }

    /// Handles every event HostListenSession reports.
    private func handleListenEvent(_ event: HostListenSession.Event, mode: DictationMode) {
        switch event {
        case .ready:
            break
        case .partial(_, let text):
            // Live in-progress text. The host always streams the raw heard
            // speech here, never a partial translation/answer (see
            // OverlayContent.liveText), so translate mode shows the source
            // language live and only swaps to the translation once
            // `.final` lands; for Agent it's the question being asked,
            // shown as a draft row in AgentChatWindowController.
            guard handsFreeMode == mode else { break }
            if mode == .respond {
                AgentChatWindowController.shared.setLiveQuestion(text)
            } else {
                OverlayWindowController.shared.show(text.isEmpty ? .listening : .liveText(text), mode: mode)
            }
        case .speechStart:
            noSpeechTimer?.invalidate()
            noSpeechTimer = nil
        case .speechEnd:
            if handsFreeMode == mode {
                scheduleNoSpeechTimeout(mode: mode)
                if mode == .respond {
                    // The pause that ends an utterance is also the moment
                    // the host starts working on its answer — show that
                    // immediately rather than waiting for stopHostListening
                    // (which only fires when the whole session ends, not
                    // between utterances within one).
                    AgentChatWindowController.shared.setThinking(true)
                }
            }
        case .final(_, let text, let translatedText, let speakerLabel):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { break }
            HistoryStore.shared.add(mode: mode, text: text, translatedText: translatedText, speakerLabel: speakerLabel)
            if mode == .respond {
                // Shown in the persistent Agent chat window instead of
                // pasted at the cursor — see AgentChatWindowController.
                // An answer landing uninvited in whatever text field has
                // focus is surprising in a way a transcript/translation
                // isn't, so Agent is read-only at the cursor.
                AgentChatWindowController.shared.addTurn(question: text, answer: translatedText ?? text, speakerLabel: speakerLabel)
                break
            }
            injector.paste(mode == .translate ? (translatedText ?? text) : text)
            let stillListening = handsFreeMode == mode
            let holdSeconds: TimeInterval = stillListening ? 2 : 3
            pendingResultFlash = true
            OverlayWindowController.shared.show(.result(text: text, translatedText: translatedText, speakerLabel: speakerLabel), mode: mode, autoHideAfter: holdSeconds)
            Task {
                try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000))
                pendingResultFlash = false
                if stillListening, handsFreeMode == mode {
                    OverlayWindowController.shared.show(.listening, mode: mode)
                }
            }
        case .utteranceError(_, let message):
            // Don't tear down the session over one bad utterance — the
            // host keeps listening for the next one regardless.
            print("[OpenVoice] host listen utterance error: \(message)")
        case .connectionError(let message):
            print("[OpenVoice] host listen connection error: \(message)")
            noSpeechTimer?.invalidate()
            noSpeechTimer = nil
            pcmStreamer?.stop()
            pcmStreamer = nil
            listenSession = nil
            handsFreeMode = nil
            status = .error(message)
            if mode == .respond {
                // The chat window itself stays open (it's persistent, not
                // transient) — just stop the "Listening…"/"Thinking…" rows.
                AgentChatWindowController.shared.sessionDidEnd()
            } else {
                OverlayWindowController.shared.hide()
            }
        case .done:
            if mode == .respond {
                AgentChatWindowController.shared.sessionDidEnd()
            } else if !pendingResultFlash {
                OverlayWindowController.shared.hide()
            }
            listenSession = nil
            status = .idle
        }
    }
}
