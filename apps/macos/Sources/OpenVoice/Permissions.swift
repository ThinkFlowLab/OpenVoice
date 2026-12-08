import ApplicationServices
import CoreGraphics

/// The two permissions the hotkey and the paste need beyond the microphone
/// (which macOS asks for by itself the first time it is used).
@MainActor
enum Permissions {
    /// Accessibility: posting ⌘V into other apps.
    static var accessibility: Bool { AXIsProcessTrusted() }
    /// Input Monitoring: seeing the hotkey while another app is focused.
    static var inputMonitoring: Bool { CGPreflightListenEventAccess() }

    /// Shows the system prompt for each one still missing; the user grants
    /// it in System Settings → Privacy & Security, then relaunches.
    static func requestMissing() {
        if !accessibility {
            // kAXTrustedCheckOptionPrompt's value; the C global itself is a
            // mutable var, which Swift 6 won't read from concurrent code.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        if !inputMonitoring {
            _ = CGRequestListenEventAccess()
        }
    }
}
