import Foundation

/// Picks the English or Chinese string depending on AppSettings.appLanguage
/// — a deliberately simple stand-in for a real Localizable.strings/String
/// Catalog setup, since the app's whole UI is small enough that inlining
/// both strings at each call site is easier to keep in sync than a separate
/// lookup table. Views call this directly in their body, so they must also
/// observe `AppSettings.shared` (e.g. `@ObservedObject var settings =
/// AppSettings.shared`) for SwiftUI to re-render them when the language
/// toggle changes.
func tr(_ en: String, _ zh: String) -> String {
    AppSettings.shared.appLanguage == .chinese ? zh : en
}
