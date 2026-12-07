import SwiftUI

/// OpenVoice lives in the menu bar. Packaged as an .app it has no Dock icon
/// (LSUIElement); run with `swift run`, macOS still shows one.
@main
struct OpenVoiceApp: App {
    @ObservedObject private var settings = AppSettings.shared

    var body: some Scene {
        MenuBarExtra("OpenVoice", systemImage: "mic") {
            Button(tr("Quit OpenVoice", "退出 OpenVoice")) {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
