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

    private enum Keys {
        static let appLanguage = "appLanguage"
    }

    private init() {
        let defaults = UserDefaults.standard
        appLanguage = AppLanguage(rawValue: defaults.string(forKey: Keys.appLanguage) ?? "") ?? .english
    }
}
