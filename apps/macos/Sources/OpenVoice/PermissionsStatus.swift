import AVFoundation
import ApplicationServices
import AppKit
import CoreGraphics

/// Checks the three TCC permissions this app needs, and can trigger each
/// one's real "request" call — not just open System Settings and hope the
/// app is already listed there. Opening Settings without this is the bug
/// that bit us: if macOS never added this app to a permission's list (e.g.
/// after a `tccutil reset`, or a signing-identity change), there's nothing
/// in that list for the user to check, no matter how carefully they look.
/// `CGRequestListenEventAccess`/`AXIsProcessTrustedWithOptions` are what
/// actually add the (initially unchecked) entry and show the system's own
/// prompt.
final class PermissionsStatus: ObservableObject {
    @Published private(set) var microphoneGranted = false
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var accessibilityGranted = false

    var allGranted: Bool {
        microphoneGranted && inputMonitoringGranted && accessibilityGranted
    }

    init() {
        refresh()
    }

    func refresh() {
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        inputMonitoringGranted = CGPreflightListenEventAccess()
        accessibilityGranted = AXIsProcessTrusted()
    }

    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    /// Ensures this app is actually listed under Input Monitoring (adding
    /// it, unchecked, if it isn't yet) and surfaces the system prompt.
    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        refresh()
        openInputMonitoringSettings()
    }

    /// Ensures this app is actually listed under Accessibility (adding it,
    /// unchecked, if it isn't yet) and surfaces the system prompt.
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
        openAccessibilitySettings()
    }

    func openMicrophoneSettings() { open(pane: "Privacy_Microphone") }
    func openInputMonitoringSettings() { open(pane: "Privacy_ListenEvent") }
    func openAccessibilitySettings() { open(pane: "Privacy_Accessibility") }

    private func open(pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
