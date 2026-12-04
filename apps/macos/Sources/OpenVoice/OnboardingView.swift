import SwiftUI

/// Shown automatically on first launch (see MenuBarIcon.swift), and
/// reachable again later from the menu bar's "Permissions…" button in case
/// the user revokes something afterward. Polls permission status every
/// second while open so toggling a setting in System Settings and coming
/// back updates the dots without needing to relaunch anything.
struct OnboardingView: View {
    @StateObject private var permissions = PermissionsStatus()
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var pollTimer: Timer?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Welcome to OpenVoice", "欢迎使用 OpenVoice"))
                .font(.title2).bold()
            Text(tr("Three permissions are needed: to hear you, to detect the push-to-talk hotkey anywhere, and to paste the transcribed text at your cursor.",
                    "需要三项权限：听到你说话、在任何位置检测按键热键、把识别出的文字粘贴到光标位置。"))
                .font(.callout)
                .foregroundStyle(.secondary)

            PermissionRow(
                title: tr("Microphone", "麦克风"),
                detail: tr("Records what you say after you tap the hotkey.", "按一下热键后录制你说的话。"),
                granted: permissions.microphoneGranted,
                buttonTitle: tr("Allow", "允许"),
                action: { permissions.requestMicrophone() }
            )
            PermissionRow(
                title: tr("Input Monitoring", "输入监控"),
                detail: tr("Lets the app notice when the hotkey is pressed, system-wide.", "让应用能在系统范围内检测到热键被按下。"),
                granted: permissions.inputMonitoringGranted,
                buttonTitle: tr("Allow", "允许"),
                action: { permissions.requestInputMonitoring() }
            )
            PermissionRow(
                title: tr("Accessibility", "辅助功能"),
                detail: tr("Lets the app paste the result at your cursor.", "让应用能把结果粘贴到光标所在位置。"),
                granted: permissions.accessibilityGranted,
                buttonTitle: tr("Allow", "允许"),
                action: { permissions.requestAccessibility() }
            )

            HStack {
                Spacer()
                Button(permissions.allGranted ? tr("Done", "完成") : tr("Continue without granting", "暂不授权，继续")) {
                    settings.hasCompletedOnboarding = true
                    dismissWindow(id: "onboarding")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            permissions.refresh()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                permissions.refresh()
            }
        }
        .onDisappear {
            pollTimer?.invalidate()
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(granted ? Color.green : Color.red)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button(buttonTitle, action: action)
            }
        }
    }
}
