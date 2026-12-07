import Foundation

/// Talks to the host's `/v1/listen` WebSocket — hands-free streaming with
/// server-side Silero VAD doing the sentence segmentation. The client just
/// streams raw mic audio continuously (see PCMStreamer); the host decides
/// where each sentence starts and ends. Protocol: see host/sessions/
/// app.py's `listen()` and client/demo/index.html's `startFree()` for the
/// reference implementation this mirrors.
final class HostListenSession: NSObject, URLSessionWebSocketDelegate {
    enum Event {
        case ready
        case speechStart(utterance: Int)
        case partial(utterance: Int, text: String)
        case speechEnd(utterance: Int)
        /// `text`/`translatedText` follow the same convention as
        /// HostClient.TranscribeResult: translatedText is non-nil only in
        /// translate mode. `speakerLabel` is set only when AppSettings
        /// .enableSpeakerLabels is on and the host recognized or assigned
        /// a speaker — the enrolled name, or "S1"/"S2"/... for an
        /// unenrolled voice within this session.
        case final(utterance: Int, text: String, translatedText: String?, speakerLabel: String?)
        case utteranceError(utterance: Int, message: String)
        case connectionError(String)
        case done
    }

    private var task: URLSessionWebSocketTask?
    private let onEvent: (Event) -> Void
    /// Translate and respond both put their "headline" text (translation /
    /// answer) in the host's `text` field and the raw heard speech in
    /// `raw` — see the .final case in handle(). Transcribe only has one.
    private let usesAnswerSlot: Bool
    /// The "start" message, built in init but not sent until the socket
    /// actually finishes its handshake (urlSession(_:webSocketTask:
    /// didOpenWithProtocol:) below) — sending it right after resume()
    /// races ahead of the handshake and fails with "Socket is not
    /// connected" instead of queuing, at least for a plain ws:// to
    /// localhost with no subprotocol negotiated.
    private let startMessage: [String: Any]
    /// sendAudio can be called (by PCMStreamer's mic callback) before the
    /// handshake completes — drop those frames rather than hit the same
    /// "Socket is not connected" error; a few milliseconds of leading
    /// audio is harmless to lose.
    private var isOpen = false
    /// Set once the "done" event has been handled — the host closes the
    /// socket right after sending it (confirmed: a plain WebSocket close,
    /// code 1000), so the *next* receive() in the loop fails with "Socket
    /// is not connected". Without this guard, that spurious failure fired
    /// a .connectionError right after the correct .done, stomping
    /// DictationController's status back from .idle to .error every single
    /// time a session ended normally — not a real connection problem.
    private var isDone = false

    init(mode: DictationMode, targetLanguage: String?, onEvent: @escaping (Event) -> Void) {
        self.usesAnswerSlot = mode == .translate || mode == .respond
        self.onEvent = onEvent

        var options: [String: Any] = ["language": "auto", "speed": AppSettings.shared.speedPreference]
        switch mode {
        case .translate:
            options["mode"] = "translate"
            if let targetLanguage, !targetLanguage.isEmpty {
                options["output_language"] = HostClient.outputLanguageCode(for: targetLanguage)
            }
        case .respond:
            // No output_language: respond answers in whatever language it
            // was asked in, same as the demo client's default. No MCP
            // tools are enabled on the host yet, so this is Q&A only —
            // no tool/confirm events will arrive.
            options["mode"] = "respond"
        case .transcribe:
            options["mode"] = "transcribe"
        }
        if let dictionary = VocabularyStore.shared.dictionaryPayload {
            options["dictionary"] = dictionary
        }
        self.startMessage = [
            "type": "start",
            "audio": ["encoding": "pcm_s16le", "sample_rate": 16000, "channels": 1],
            "options": options,
            "vad": ["model": "silero", "end_silence_ms": AppSettings.shared.endSilenceMs, "partials": true],
            "speakers": AppSettings.shared.enableSpeakerLabels,
        ]
        super.init()

        var base = AppSettings.shared.hostBaseURL
        if base.hasPrefix("https://") {
            base = "wss://" + base.dropFirst("https://".count)
        } else if base.hasPrefix("http://") {
            base = "ws://" + base.dropFirst("http://".count)
        }
        guard let url = URL(string: base)?.appendingPathComponent("v1/listen") else { return }

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        receiveLoop()
    }

    /// Fires once the WebSocket handshake actually completes — only now is
    /// it safe to send.
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        isOpen = true
        sendJSON(startMessage)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isDone, let error else { return }
        onEvent(.connectionError(error.localizedDescription))
    }

    func sendAudio(_ data: Data) {
        guard isOpen else { return }
        task?.send(.data(data)) { error in
            if let error {
                print("[OpenVoice] HostListenSession send error: \(error)")
            }
        }
    }

    /// Flushes any in-progress utterance and ends the session; the host
    /// replies with "done" and closes the socket.
    func stop() {
        sendJSON(["type": "stop"])
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(string)) { error in
            if let error {
                print("[OpenVoice] HostListenSession send error: \(error)")
            }
        }
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self, !self.isDone else { return }
            switch result {
            case .failure(let error):
                guard !self.isDone else { return }
                self.onEvent(.connectionError(error.localizedDescription))
            case .success(let message):
                if case .string(let text) = message {
                    self.handle(text)
                }
                if !self.isDone {
                    self.receiveLoop()
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }
        let utterance = obj["utterance"] as? Int ?? 0

        switch type {
        case "ready":
            onEvent(.ready)
        case "speech_start":
            onEvent(.speechStart(utterance: utterance))
        case "partial":
            onEvent(.partial(utterance: utterance, text: obj["text"] as? String ?? ""))
        case "speech_end":
            onEvent(.speechEnd(utterance: utterance))
        case "final":
            let result = obj["result"] as? [String: Any] ?? [:]
            let text = result["text"] as? String ?? ""
            let raw = result["raw"] as? String ?? text
            let speaker = obj["speaker"] as? [String: Any]
            let speakerLabel = (speaker?["name"] as? String) ?? (speaker?["id"] as? String)
            onEvent(.final(
                utterance: utterance,
                text: usesAnswerSlot ? raw : text,
                translatedText: usesAnswerSlot ? text : nil,
                speakerLabel: speakerLabel
            ))
        case "error":
            let message = (obj["error"] as? [String: Any])?["message"] as? String ?? "Unknown error."
            onEvent(.utteranceError(utterance: utterance, message: message))
        case "done":
            isDone = true
            onEvent(.done)
        default:
            break  // speech_dropped, transcript, confirm, reset, tool, delta — not used by transcribe/translate yet
        }
    }
}
