import Foundation

/// English or Chinese, following AppSettings.appLanguage. The UI is small
/// enough that keeping both strings at each call site is simpler than a
/// String Catalog. A view that calls this must observe AppSettings.shared,
/// so it redraws when the language changes.
@MainActor
func tr(_ en: String, _ zh: String) -> String {
    AppSettings.shared.appLanguage == .chinese ? zh : en
}
