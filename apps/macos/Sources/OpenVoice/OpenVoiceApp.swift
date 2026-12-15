import SwiftUI

/// OpenVoice lives in the menu bar. Packaged as an .app it has no Dock icon
/// (LSUIElement); run with `swift run`, macOS still shows one.
@main
struct OpenVoiceApp: App {
    @StateObject private var controller = DictationController()
    @ObservedObject private var supervisor = HostSupervisor.shared

    init() {
        HostSupervisor.shared.start()
        PreviousApp.shared.start()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(controller: controller)
        } label: {
            MenuBarIcon(symbol: statusSymbol)
        }
        .menuBarExtraStyle(.window)

        Window("OpenVoice", id: "settings") {
            MainWindowView()
        }

        Window(tr("Welcome to OpenVoice", "欢迎使用 OpenVoice"), id: "onboarding") {
            OnboardingView()
        }
    }

    private var statusSymbol: String {
        switch controller.status {
        case .idle: return supervisor.loadingModels ? "hourglass" : "mic"
        case .listening: return "mic.fill"
        case .finishing: return "waveform"
        case .error: return "exclamationmark.triangle"
        }
    }
}

/// The menu bar icon. Unlike the dropdown's content, which is built only
/// when clicked, it is drawn at launch: the one reliable place to open the
/// permissions walkthrough on first launch.
private struct MenuBarIcon: View {
    let symbol: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: symbol)
            .task {
                guard !AppSettings.shared.hasCompletedOnboarding else { return }
                // openWindow can silently no-op if the other Window scenes
                // haven't finished registering yet, a race this view's .task
                // (run as soon as the menu bar icon itself appears) can lose
                // on a fast relaunch, e.g. right after reopen(). Retry until
                // the window actually shows up.
                for _ in 0..<20 {
                    openWindow(id: "onboarding")
                    if NSApp.windows.contains(where: { $0.identifier?.rawValue == "onboarding" }) { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}
