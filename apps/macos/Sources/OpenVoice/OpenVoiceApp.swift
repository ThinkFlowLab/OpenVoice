import SwiftUI

/// OpenVoice lives in the menu bar. Packaged as an .app it has no Dock icon
/// (LSUIElement); run with `swift run`, macOS still shows one.
@main
struct OpenVoiceApp: App {
    @StateObject private var controller = DictationController()
    @ObservedObject private var settings = AppSettings.shared

    var body: some Scene {
        MenuBarExtra {
            Text(statusText)
            Divider()
            Button(tr("Quit OpenVoice", "退出 OpenVoice")) {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            Image(systemName: statusSymbol)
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

    private var statusText: String {
        switch controller.status {
        case .idle: return tr("Tap Left Option to dictate", "按一下左 Option 开始听写")
        case .listening: return tr("Listening… tap again or press Esc to stop", "正在聆听…再按一次或按 Esc 停止")
        case .finishing: return tr("Finishing…", "正在完成…")
        case .error(let message): return tr("Error: ", "出错：") + message
        }
    }
}
