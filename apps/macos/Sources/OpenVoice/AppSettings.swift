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

/// User settings, persisted in UserDefaults. One shared instance, observed
/// by the views that show them, and used only on the main actor.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var appLanguage: AppLanguage {
        didSet { UserDefaults.standard.set(appLanguage.rawValue, forKey: Keys.appLanguage) }
    }

    /// The local host (host/sessions), started on this Mac; see host/README.md.
    @Published var hostBaseURL: String {
        didSet { UserDefaults.standard.set(hostBaseURL, forKey: Keys.hostBaseURL) }
    }

    static let defaultHostBaseURL = "http://127.0.0.1:8765"

    /// hostBaseURL as a URL, or the default when the text isn't one.
    var hostURL: URL {
        URL(string: hostBaseURL).flatMap { $0.scheme == nil ? nil : $0 } ?? URL(string: Self.defaultHostBaseURL)!
    }

    /// The key that starts and stops dictation. Left Option by default:
    /// every Mac keyboard has one.
    @Published var transcribeHotkey: HotkeyOption {
        didSet { UserDefaults.standard.set(transcribeHotkey.rawValue, forKey: Keys.transcribeHotkey) }
    }

    private enum Keys {
        static let appLanguage = "appLanguage"
        static let hostBaseURL = "hostBaseURL"
        static let transcribeHotkey = "transcribeHotkey"
    }

    private init() {
        let defaults = UserDefaults.standard
        appLanguage = AppLanguage(rawValue: defaults.string(forKey: Keys.appLanguage) ?? "") ?? .english
        hostBaseURL = defaults.string(forKey: Keys.hostBaseURL) ?? Self.defaultHostBaseURL
        transcribeHotkey = HotkeyOption(rawValue: defaults.string(forKey: Keys.transcribeHotkey) ?? "") ?? .leftOption
    }
}
