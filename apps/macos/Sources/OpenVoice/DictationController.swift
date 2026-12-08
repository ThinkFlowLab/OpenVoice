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

/// Hands-free dictation: tap the hotkey to start listening, speak as many
/// sentences as you like (the host finds where each one ends and its
/// transcript is pasted at the cursor), tap it again or press Esc to stop.
@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var status: DictationStatus = .idle

    /// A session with no speech for this long stops by itself.
    private static let silenceTimeout: Duration = .seconds(8)
    /// After stop, how long to wait for the host's `done` before giving up.
    private static let finishTimeout: Duration = .seconds(30)

    private let log = Logger(subsystem: "dev.openvoice.app", category: "dictation")
    private let injector = TextInjector()
    private let overlay = OverlayWindowController.shared
    private var hotkey: HotkeyMonitor?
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
        hotkeyChange = AppSettings.shared.$transcribeHotkey.sink { [weak self] _ in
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
        hotkey?.invalidate()
        hotkey = HotkeyMonitor(option: AppSettings.shared.transcribeHotkey) { [weak self] in self?.toggle() }
        escape?.invalidate()
        escape = EscapeKeyMonitor { [weak self] in
            if self?.status == .listening { self?.stop() }
        }
    }

    /// Starts a session, or stops the one that is listening. A tap while the
    /// last sentence is still finishing is ignored.
    func toggle() {
        switch status {
        case .idle, .error: start()
        case .listening: stop()
        case .finishing: break
        }
    }

    private func start() {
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
        // A host without the fast model would refuse every sentence.
        let speed: SpeechSpeed = HostStatus.shared.fastAvailable ? settings.speechSpeed : .accurate
        let session = HostListenSession(hostBaseURL: settings.hostURL, endSilenceMs: settings.endSilenceMs,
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
        case .transcript(let text):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { break }
            injector.paste(text)
            History.shared.add(text)
            // Then back to what the session is doing; `done` hides the card.
            overlay.flash(.result(text), for: 2) { [weak self] in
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
