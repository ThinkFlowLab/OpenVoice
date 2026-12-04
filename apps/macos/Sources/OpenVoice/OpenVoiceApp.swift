import SwiftUI

/// Menu-bar-only app (no Dock icon — set `LSUIElement` in Info.plist, see
/// ../README.md). `DictationController` owns the whole push-to-talk
/// dictation loop and starts listening for the global hotkey as soon as
/// it's created.
@main
struct OpenVoiceApp: App {
    @StateObject private var controller = DictationController()

    init() {
        // Redirect stdout/stderr to a fixed file regardless of how this app
        // was launched. This matters because running the raw executable
        // directly from a shell (`.../OpenVoice.app/Contents/MacOS/OpenVoice
        // &`) rather than through LaunchServices (`open OpenVoice.app`, or a
        // double-click) can make macOS attribute TCC checks like
        // AXIsProcessTrusted() to the *launching shell*, not this app — so
        // this app must be launched with `open` for Accessibility grants to
        // apply to it at all. Logging to a fixed path means debug output
        // keeps working either way instead of depending on shell redirection.
        let logDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OpenVoice")
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logPath = logDir.appendingPathComponent("openvoice.log").path
        freopen(logPath, "a", stdout)
        freopen(logPath, "a", stderr)
        // stdout is fully buffered (not line-buffered) when it's redirected
        // to a file instead of a terminal, so the debug `print()` calls
        // scattered around this app can sit in memory and vanish if the
        // process is killed rather than exiting cleanly. Disable buffering
        // so every print shows up immediately — useful while this is still
        // being bring-up tested; fine to remove once it isn't needed anymore.
        setvbuf(stdout, nil, _IONBF, 0)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(controller: controller)
        } label: {
            MenuBarIcon(controller: controller)
        }
        .menuBarExtraStyle(.window)

        Window("OpenVoice", id: "settings") {
            MainWindowView()
        }

        Window("OpenVoice Permissions", id: "onboarding") {
            OnboardingView()
        }
    }
}

/// The menu bar label itself (always rendered at launch, unlike the
/// dropdown content which only builds when clicked) — used as the one
/// reliable place to open the onboarding window automatically on first
/// launch.
private struct MenuBarIcon: View {
    @ObservedObject var controller: DictationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: controller.statusSymbolName)
            .task {
                if !AppSettings.shared.hasCompletedOnboarding {
                    openWindow(id: "onboarding")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
    }
}
