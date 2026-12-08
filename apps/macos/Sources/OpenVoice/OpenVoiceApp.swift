import SwiftUI

/// OpenVoice lives in the menu bar. Packaged as an .app it has no Dock icon
/// (LSUIElement); run with `swift run`, macOS still shows one.
@main
struct OpenVoiceApp: App {
    @StateObject private var controller = DictationController()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(controller: controller)
        } label: {
            Image(systemName: statusSymbol)
        }
        .menuBarExtraStyle(.window)

        Window("OpenVoice", id: "settings") {
            MainWindowView()
        }
    }

    private var statusSymbol: String {
        switch controller.status {
        case .idle: return "mic"
        case .listening: return "mic.fill"
        case .finishing: return "waveform"
        case .error: return "exclamationmark.triangle"
        }
    }
}
