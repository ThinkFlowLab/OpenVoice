import Combine
import Foundation
import os

enum DictationStatus: Equatable {
    case idle
    /// The microphone streams to the host; each sentence is pasted when it ends.
    case listening
    /// Stopped; the host is finishing the last sentence.
    case finishing
    case error(String)
}

/// Hands-free dictation: tap a mode's hotkey to start listening, speak as
/// many sentences as you like (the host finds where each one ends, and its
/// transcript or translation is pasted at the cursor), tap the same key
/// again or press Esc to stop. Another mode's key is ignored meanwhile.
@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var status: DictationStatus = .idle
    /// The running (or last) session's mode.
    @Published private(set) var mode: DictationMode = .transcribe

    /// A session with no speech for this long stops by itself.
    private static let silenceTimeout: Duration = .seconds(8)
    /// After stop, how long to wait for the host's `done` before giving up.
    private static let finishTimeout: Duration = .seconds(30)

    private let log = Logger(subsystem: "dev.openvoice.app", category: "dictation")
    private let injector = TextInjector()
    private let overlay = OverlayWindowController.shared
    private var hotkeys: [HotkeyMonitor] = []
    private var escape: EscapeKeyMonitor?
    private var session: HostListenSession?
    /// Changes whenever a session starts or ends, so that events an ended
    /// session had already queued can't act on the next one.
    private var sessionID = 0
    private var streamer: PCMStreamer?
    private var timer: Task<Void, Never>?
    private var hotkeyChange: AnyCancellable?
    private var inputMonitoringChange: AnyCancellable?

    init() {
        // A new hotkey takes effect at once, without a relaunch.
        let settings = AppSettings.shared
        hotkeyChange = settings.$transcribeHotkey.combineLatest(settings.$translateHotkey).sink { [weak self] _ in
            // @Published fires before the property changes: read it after.
            DispatchQueue.main.async { self?.watchKeys() }
        }
        // So does Input Monitoring: monitors made before it was granted
        // see nothing until they are made again.
        Task { await HostStatus.shared.refresh() }
        inputMonitoringChange = Permissions.shared.$inputMonitoring.dropFirst().filter { $0 }.sink { [weak self] _ in
            self?.watchKeys()
        }
    }

    private func watchKeys() {
        hotkeys.forEach { $0.invalidate() }
        let settings = AppSettings.shared
        hotkeys = [(settings.transcribeHotkey, DictationMode.transcribe), (settings.translateHotkey, .translate)].map { key, mode in
            HotkeyMonitor(option: key) { [weak self] in self?.toggle(mode) }
        }
        escape?.invalidate()
        escape = EscapeKeyMonitor { [weak self] in
            if self?.status == .listening { self?.stop() }
        }
    }

    /// Starts a session in `mode`, or stops the one listening in it. A tap
    /// while the last sentence is still finishing is ignored.
    func toggle(_ mode: DictationMode) {
        switch status {
        case .idle, .error: start(mode)
        case .listening where mode == self.mode: stop()
        case .listening, .finishing: break
        }
    }

    private func start(_ mode: DictationMode) {
        let settings = AppSettings.shared
        // Settings asks before saving a host that isn't on this Mac; this
        // also covers one written to the defaults some other way.
        guard settings.hostIsAllowed else {
            fail(tr("The host isn't on this Mac. Confirm it in Settings → Host first.",
                    "Host 不在本机。请先在 设置 → Host 中确认。"))
            return
        }
        sessionID += 1
        let id = sessionID
        self.mode = mode
        // A host without the fast model would refuse every sentence.
        let speed: SpeechSpeed = HostStatus.shared.fastAvailable ? settings.speechSpeed : .accurate
        let session = HostListenSession(hostBaseURL: settings.hostURL, mode: mode,
                                        outputLanguage: mode == .translate ? settings.targetLanguage : nil,
                                        endSilenceMs: settings.endSilenceMs,
                                        dictionary: Vocabulary.shared.words, speed: speed.rawValue) { [weak self] event in
            guard let self, self.sessionID == id else { return }
            self.handle(event)
        }
        let streamer = PCMStreamer()
        do {
            try streamer.start { [session] chunk in session.sendAudio(chunk) }
        } catch {
            session.cancel()
            fail(error.localizedDescription)
            return
        }
        self.session = session
        self.streamer = streamer
        status = .listening
        overlay.mode = mode
        overlay.show(.listening)
        expire(after: Self.silenceTimeout) { $0.stop() }
    }

    private func stop() {
        guard status == .listening else { return }
        streamer?.stop()
        streamer = nil
        status = .finishing
        overlay.show(.finishing)
        session?.stop()
        expire(after: Self.finishTimeout) { $0.fail(tr("The host didn't finish in time.", "Host 未能及时完成。")) }
    }

    private func handle(_ event: HostListenSession.Event) {
        switch event {
        case .ready:
            break
        case .partial(let text):
            if status == .listening, !text.isEmpty { overlay.show(.live(text)) }
        case .speechStart:
            timer?.cancel()
        case .speechEnd, .speechDropped:
            // speech_start stopped the silence timer: start it again.
            if status == .listening { expire(after: Self.silenceTimeout) { $0.stop() } }
        case .translationFailed(let raw):
            // Nothing is pasted or kept: the user sees what was lost.
            let heard = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            overlay.flash(.error(tr("Couldn't translate, so nothing was pasted: ", "翻译失败，未粘贴：") + heard), for: 4) { [weak self] in
                switch self?.status {
                case .listening: .listening
                case .finishing: .finishing
                default: nil
                }
            }
        case .transcript(let text, let raw):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { break }
            injector.paste(text)
            // In Translate, what was heard goes first and the pasted translation under it.
            let heard = mode == .translate ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : text
            let translation = mode == .translate ? text : nil
            History.shared.add(heard, mode: mode, translation: translation)
            // Then back to what the session is doing; `done` hides the card.
            overlay.flash(.result(heard, translation: translation), for: 2) { [weak self] in
                switch self?.status {
                case .listening: .listening
                case .finishing: .finishing
                default: nil
                }
            }
        case .sentenceFailed(let message):
            log.error("A sentence failed: \(message, privacy: .public)")
        case .failed(let message):
            fail(message)
        case .done:
            end()
            status = .idle
            if !overlay.isFlashing { overlay.hide() }
        }
    }

    private func fail(_ message: String) {
        log.error("Dictation failed: \(message, privacy: .public)")
        end()
        status = .error(message)
        overlay.flash(.error(message), for: 4) { nil }
    }

    /// Releases the microphone and the session.
    private func end() {
        timer?.cancel()
        timer = nil
        streamer?.stop()
        streamer = nil
        session?.cancel()
        session = nil
        sessionID += 1
        Task { await HostStatus.shared.refresh() }
    }

    /// Runs `action` after `delay`, unless another expire() or end() comes first.
    private func expire(after delay: Duration, _ action: @escaping @MainActor (DictationController) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            action(self)
        }
    }
}
