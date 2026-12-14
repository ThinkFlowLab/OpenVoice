import Foundation

/// The app's own UI language, independent of the Mac's system language.
/// See `tr(_:_:)` in Localization.swift.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english
    case chinese

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .chinese: return "中文"
        }
    }
}

/// Which speech model recognises what you say (`options.speed`): the full
/// one, or the host's smaller 4-bit one, which answers sooner.
enum SpeechSpeed: String {
    case accurate
    case fast
}

/// What Summary pastes (`options.form`).
enum SummaryForm: String, CaseIterable, Identifiable {
    case paragraph
    case bullets

    var id: String { rawValue }

    @MainActor var label: String {
        switch self {
        case .paragraph: return tr("A paragraph", "一段话")
        case .bullets: return tr("Bullet points", "要点列表")
        }
    }
}

/// When Transcribe and Translate put text at the cursor.
enum InsertMode: String {
    /// Each sentence as it ends.
    case asYouSpeak
    /// The whole session once, after a second tap of the hotkey.
    case afterConfirm
}

/// How long a session waits through silence before it stops by itself,
/// when Accessibility mode is on.
enum AutoStop: String, CaseIterable, Identifiable {
    case seconds30
    case seconds60
    /// Only the hotkey, Stop or Esc ends the session.
    case never

    var id: String { rawValue }

    var duration: Duration? {
        switch self {
        case .seconds30: return .seconds(30)
        case .seconds60: return .seconds(60)
        case .never: return nil
        }
    }

    @MainActor var label: String {
        switch self {
        case .seconds30: return tr("After 30 seconds", "30 秒后")
        case .seconds60: return tr("After 60 seconds", "60 秒后")
        case .never: return tr("Only when I stop it", "只在我手动停止时")
        }
    }
}

/// User settings, persisted in UserDefaults. One shared instance, observed
/// by the views that show them, and used only on the main actor.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var appLanguage: AppLanguage {
        didSet { UserDefaults.standard.set(appLanguage.rawValue, forKey: Keys.appLanguage) }
    }

    /// The host: the one inside the app (HostSupervisor), or one already
    /// running here, such as one started from the sources. Always on this
    /// Mac, so audio never leaves it.
    nonisolated static let hostURL = URL(string: "http://127.0.0.1:8765")!

    /// CFBundleShortVersionString (build-app.sh), shown in the menu bar's
    /// About OpenVoice panel, and sent to the host so /v1/health reports it
    /// too (issue #218). "0.1.0" for `swift run`, which has no Info.plist.
    nonisolated static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"

    /// The key that starts and stops dictation. Left Option by default:
    /// every Mac keyboard has one.
    @Published var transcribeHotkey: HotkeyOption {
        didSet { UserDefaults.standard.set(transcribeHotkey.rawValue, forKey: Keys.transcribeHotkey) }
    }

    /// The key that starts and stops Translate. Left Command by default:
    /// a tap on its own (see HotkeyMonitor) never collides with ⌘ shortcuts.
    @Published var translateHotkey: HotkeyOption {
        didSet { UserDefaults.standard.set(translateHotkey.rawValue, forKey: Keys.translateHotkey) }
    }

    /// What Translate translates into: an `output_language` code from
    /// LanguagePreset.
    /// The key that starts and stops Agent. Left Control by default.
    @Published var respondHotkey: HotkeyOption {
        didSet { UserDefaults.standard.set(respondHotkey.rawValue, forKey: Keys.respondHotkey) }
    }

    /// Whether Agent, started with text selected in another app, rewrites
    /// that text ("shorter", "more formal") and pastes the result over it.
    @Published var editSelection: Bool {
        didSet { UserDefaults.standard.set(editSelection, forKey: Keys.editSelection) }
    }

    /// The key that starts and stops Summary. Right Option by default: a
    /// tap on Shift alone switches input sources in Chinese input methods.
    @Published var summaryHotkey: HotkeyOption {
        didSet { UserDefaults.standard.set(summaryHotkey.rawValue, forKey: Keys.summaryHotkey) }
    }

    @Published var summaryForm: SummaryForm {
        didSet { UserDefaults.standard.set(summaryForm.rawValue, forKey: Keys.summaryForm) }
    }

    @Published var targetLanguage: String {
        didSet { UserDefaults.standard.set(targetLanguage, forKey: Keys.targetLanguage) }
    }

    /// How long a pause ends a sentence: the host's `vad.end_silence_ms`.
    /// Shorter pastes sooner but can cut a slow speaker off mid-sentence.
    @Published var endSilenceMs: Int {
        didSet { UserDefaults.standard.set(endSilenceMs, forKey: Keys.endSilenceMs) }
    }

    /// Whether the permissions walkthrough was closed once; until then it
    /// opens at launch.
    /// Whether History keeps what was dictated. Off by default: like the
    /// host, the app stores nothing unless asked to.
    @Published var keepHistory: Bool {
        didSet { UserDefaults.standard.set(keepHistory, forKey: Keys.keepHistory) }
    }

    @Published var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    /// Whether the three mode hotkeys start and stop listening. Off, modes
    /// are started from the menu bar dropdown and stopped with the card's
    /// Stop button (or Esc). On by default.
    @Published var useHotkeys: Bool {
        didSet { UserDefaults.standard.set(useHotkeys, forKey: Keys.useHotkeys) }
    }

    /// Whether Transcribe pastes what was said cleaned up (fillers,
    /// stutters and self-corrections removed) or word for word. On by
    /// default: clean-up is what Listen promises.
    /// Holding a hotkey talks while it is held (push-to-talk). Off by
    /// default: ⌘, a default hotkey, is often held before a shortcut.
    @Published var holdToTalk: Bool {
        didSet { UserDefaults.standard.set(holdToTalk, forKey: Keys.holdToTalk) }
    }

    @Published var insertMode: InsertMode {
        didSet { UserDefaults.standard.set(insertMode.rawValue, forKey: Keys.insertMode) }
    }

    @Published var cleanUp: Bool {
        didSet { UserDefaults.standard.set(cleanUp, forKey: Keys.cleanUp) }
    }

    /// Whether a question spoken to Agent goes into the Agent window's box,
    /// to check and edit before it is asked, instead of being asked at once.
    /// Off by default.
    @Published var agentDraft: Bool {
        didSet { UserDefaults.standard.set(agentDraft, forKey: Keys.agentDraft) }
    }

    /// Used only when the host has the fast model (HostStatus.fastAvailable).
    @Published var speechSpeed: SpeechSpeed {
        didSet { UserDefaults.standard.set(speechSpeed.rawValue, forKey: Keys.speechSpeed) }
    }

    /// The speech model on this Mac (Model tab); changing it swaps the server.
    @Published var speechModel: SpeechModel {
        didSet {
            guard speechModel != oldValue else { return }
            UserDefaults.standard.set(speechModel.rawValue, forKey: SpeechModel.defaultsKey)
            HostSupervisor.shared.applySpeechModel()
        }
    }

    /// Accessibility mode: more time for people who stutter or pause for
    /// long. Off by default, and off changes nothing.
    @Published var accessibilityMode: Bool {
        didSet {
            UserDefaults.standard.set(accessibilityMode, forKey: Keys.accessibilityMode)
            endSilenceMs = Self.endSilence(endSilenceMs, accessibilityMode: accessibilityMode)
        }
    }

    /// With Accessibility mode on: when a silent session stops by itself.
    @Published var autoStop: AutoStop {
        didSet { UserDefaults.standard.set(autoStop.rawValue, forKey: Keys.autoStop) }
    }

    /// A session with no speech for this long stops by itself; nil, never.
    var silenceTimeout: Duration? { Self.silenceTimeout(accessibilityMode: accessibilityMode, autoStop: autoStop) }

    nonisolated static func silenceTimeout(accessibilityMode: Bool, autoStop: AutoStop) -> Duration? {
        accessibilityMode ? autoStop.duration : defaultSilenceTimeout
    }

    /// Without Accessibility mode, a session silent this long stops by itself.
    nonisolated static let defaultSilenceTimeout: Duration = .seconds(8)

    /// The host's default for `vad.end_silence_ms`.
    static let defaultEndSilenceMs = 512
    /// Accessibility mode waits at least this long: a block mid-sentence
    /// mustn't end the sentence.
    nonisolated static let accessibleEndSilenceMs = 1500

    /// The pause slider's range: up to 2000 ms, or the host's limit of
    /// 4000 ms with Accessibility mode on.
    var endSilenceRange: ClosedRange<Int> { Self.endSilenceRange(accessibilityMode: accessibilityMode) }

    nonisolated static func endSilenceRange(accessibilityMode: Bool) -> ClosedRange<Int> {
        200...(accessibilityMode ? 4000 : 2000)
    }

    /// `ms` in the slider's range; with Accessibility mode on, at least
    /// accessibleEndSilenceMs. Turning the mode off keeps the pause, up to 2000 ms.
    nonisolated static func endSilence(_ ms: Int, accessibilityMode: Bool) -> Int {
        let range = endSilenceRange(accessibilityMode: accessibilityMode)
        let wanted = accessibilityMode ? max(ms, accessibleEndSilenceMs) : ms
        return min(max(wanted, range.lowerBound), range.upperBound)
    }

    private enum Keys {
        static let appLanguage = "appLanguage"
        static let transcribeHotkey = "transcribeHotkey"
        static let translateHotkey = "translateHotkey"
        static let respondHotkey = "respondHotkey"
        static let editSelection = "editSelection"
        static let summaryHotkey = "summaryHotkey"
        static let summaryForm = "summaryForm"
        static let targetLanguage = "outputLanguage"
        static let endSilenceMs = "endSilenceMs"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let keepHistory = "keepHistory"
        static let speechSpeed = "speechSpeed"
        static let cleanUp = "cleanUp"
        static let useHotkeys = "useHotkeys"
        static let holdToTalk = "holdToTalk"
        static let insertMode = "insertMode"
        static let agentDraft = "agentDraft"
        static let accessibilityMode = "accessibilityMode"
        static let autoStop = "autoStop"
    }

    private init() {
        let defaults = UserDefaults.standard
        appLanguage = AppLanguage(rawValue: defaults.string(forKey: Keys.appLanguage) ?? "") ?? .english
        let transcribe = HotkeyOption(rawValue: defaults.string(forKey: Keys.transcribeHotkey) ?? "") ?? .leftOption
        let translate = Self.free(HotkeyOption(rawValue: defaults.string(forKey: Keys.translateHotkey) ?? "") ?? .leftCommand,
                                  taken: [transcribe])
        transcribeHotkey = transcribe
        translateHotkey = translate
        let respond = Self.free(HotkeyOption(rawValue: defaults.string(forKey: Keys.respondHotkey) ?? "") ?? .leftControl,
                                taken: [transcribe, translate])
        respondHotkey = respond
        editSelection = defaults.object(forKey: Keys.editSelection) as? Bool ?? true
        summaryHotkey = Self.free(HotkeyOption(rawValue: defaults.string(forKey: Keys.summaryHotkey) ?? "") ?? .rightOption,
                                  taken: [transcribe, translate, respond])
        summaryForm = SummaryForm(rawValue: defaults.string(forKey: Keys.summaryForm) ?? "") ?? .paragraph
        targetLanguage = defaults.string(forKey: Keys.targetLanguage) ?? LanguagePreset.defaultCode
        let stored = defaults.object(forKey: Keys.endSilenceMs) as? Int ?? Self.defaultEndSilenceMs
        endSilenceMs = Self.endSilence(stored, accessibilityMode: defaults.bool(forKey: Keys.accessibilityMode))
        hasCompletedOnboarding = defaults.bool(forKey: Keys.hasCompletedOnboarding)
        keepHistory = defaults.bool(forKey: Keys.keepHistory)
        cleanUp = defaults.object(forKey: Keys.cleanUp) as? Bool ?? true
        useHotkeys = defaults.object(forKey: Keys.useHotkeys) as? Bool ?? true
        holdToTalk = defaults.bool(forKey: Keys.holdToTalk)
        insertMode = InsertMode(rawValue: defaults.string(forKey: Keys.insertMode) ?? "") ?? .asYouSpeak
        agentDraft = defaults.bool(forKey: Keys.agentDraft)
        speechSpeed = SpeechSpeed(rawValue: defaults.string(forKey: Keys.speechSpeed) ?? "") ?? .accurate
        speechModel = SpeechModel.chosen
        accessibilityMode = defaults.bool(forKey: Keys.accessibilityMode)
        autoStop = AutoStop(rawValue: defaults.string(forKey: Keys.autoStop) ?? "") ?? .seconds30
    }

    /// `wanted`, unless another hotkey has it: then the first key no other
    /// hotkey has. A default can collide with a key saved before that
    /// default existed, and one key can't start two modes.
    nonisolated static func free(_ wanted: HotkeyOption, taken: [HotkeyOption]) -> HotkeyOption {
        guard taken.contains(wanted) else { return wanted }
        return HotkeyOption.allCases.first { !taken.contains($0) } ?? wanted
    }
}
