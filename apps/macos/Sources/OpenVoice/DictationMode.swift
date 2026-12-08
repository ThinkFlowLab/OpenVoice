/// What a hotkey starts: each mode is a `/v1/listen` `options.mode`.
/// Transcribe pastes what you said; Translate pastes it in another language;
/// Agent (the host's respond mode) answers it, in the Agent window.
enum DictationMode: String, Codable, Sendable {
    case transcribe
    case translate
    case respond

    @MainActor var label: String {
        switch self {
        case .transcribe: return tr("Transcribe", "转写")
        case .translate: return tr("Translate", "翻译")
        case .respond: return tr("Agent", "Agent")
        }
    }

    /// Shared by the menu, the overlay and History, so a mode reads the
    /// same icon everywhere.
    var iconName: String {
        switch self {
        case .transcribe: return "waveform"
        case .translate: return "character.bubble"
        case .respond: return "sparkles"
        }
    }
}
