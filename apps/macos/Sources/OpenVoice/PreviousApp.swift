import AppKit

/// The app the user was in before OpenVoice: the last app other than
/// OpenVoice to become active. Opening the menu bar dropdown makes OpenVoice
/// active, so a mode started from there gives focus back to this app first,
/// and the result is pasted where the user was typing.
@MainActor
final class PreviousApp {
    static let shared = PreviousApp()

    private(set) var app: NSRunningApplication?
    private var observer: NSObjectProtocol?

    private init() {}

    func start() {
        guard observer == nil else { return }
        remember(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { PreviousApp.shared.remember(app) }
        }
    }

    private func remember(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        self.app = app
    }
}
