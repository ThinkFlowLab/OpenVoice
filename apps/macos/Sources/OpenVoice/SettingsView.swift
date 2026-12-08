import SwiftUI

/// The settings. Every change applies at once: the hotkey right away, the
/// rest from the next dictation session.
struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var supervisor = HostSupervisor.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section(tr("Hotkeys", "热键")) {
                Picker(tr("Transcribe", "转写"), selection: $settings.transcribeHotkey) {
                    ForEach(HotkeyOption.allCases.filter { $0 != settings.translateHotkey && $0 != settings.respondHotkey }) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Picker(tr("Translate", "翻译"), selection: $settings.translateHotkey) {
                    ForEach(HotkeyOption.allCases.filter { $0 != settings.transcribeHotkey && $0 != settings.respondHotkey }) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Picker(tr("Agent", "Agent"), selection: $settings.respondHotkey) {
                    ForEach(HotkeyOption.allCases.filter { $0 != settings.transcribeHotkey && $0 != settings.translateHotkey }) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Text(tr("Tap a key to start listening hands-free — no need to hold it. It keeps transcribing sentence by sentence as you pause between them, until you tap the same key again (or press Esc) to stop. Transcribe pastes the raw transcript. Translate always translates it (see below) before pasting. Agent answers what you said instead, in the Agent window, without pasting. No two can be set to the same key.",
                        "按一下即可开始免提聆听，不需要按住。只要你停顿换气，它就会自动把刚说的那句识别并粘贴，然后继续听下一句，直到再按一次同一个键（或按 Esc）才停止。转写会直接粘贴原文；翻译会先翻译（见下方目标语言）再粘贴；Agent 会回答你说的内容，显示在 Agent 窗口里，不粘贴。三个热键不能设成同一个键。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Translation", "翻译")) {
                Picker(tr("Translate to", "翻译目标语言"), selection: $settings.targetLanguage) {
                    ForEach(LanguagePreset.all, id: \.code) { preset in
                        Text(preset.label).tag(preset.code)
                    }
                }
                Text(tr("The language the Translate hotkey above translates into.",
                        "上方「翻译」热键会把语音翻译成这个语言。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Pause Detection", "停顿检测")) {
                HStack {
                    Text(tr("Cutoff after pause", "停顿截断时长"))
                    Spacer()
                    Text("\(settings.endSilenceMs) ms")
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(settings.endSilenceMs) },
                        set: { settings.endSilenceMs = Int($0) }
                    ),
                    in: Double(AppSettings.endSilenceRange.lowerBound)...Double(AppSettings.endSilenceRange.upperBound),
                    step: 50
                )
                Text(tr("How long a pause has to be before the current sentence is considered finished, finalized, and pasted. Shorter feels snappier but risks cutting off slow speakers mid-sentence; longer is more patient but adds latency before pasting. 200–2000 ms (the host's own limit).",
                        "说话停顿超过这个时长，就认为这句话说完了，立即识别并粘贴。设得短响应更快，但说话慢的人容易被提前截断；设得长更耐心等待，但粘贴会慢一点。范围 200–2000 毫秒（host 本身的限制）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Host", "Host")) {
                host
            }

            Section(tr("Permissions", "权限")) {
                Button(tr("Check system permissions…", "检查系统权限…")) {
                    openWindow(id: "onboarding")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Text(tr("Opens the Microphone / Input Monitoring / Accessibility permission walkthrough.",
                        "打开麦克风 / 输入监控 / 辅助功能权限引导。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Language", "语言")) {
                Picker(tr("App language", "界面语言"), selection: $settings.appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                Text(tr("Changes every label in this app immediately — not the Mac's system language.",
                        "立即切换本应用所有界面文字，不影响系统语言。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 360)
    }

    /// The host's state, and where its log is.
    @ViewBuilder private var host: some View {
        let (text, color): (String, Color) = switch supervisor.state {
        case .off where HostSupervisor.bundledHost == nil:
            (tr("This build has no host inside: start one at \(AppSettings.hostURL.absoluteString)",
                "这个构建没有内置 host：请在 \(AppSettings.hostURL.absoluteString) 启动一个"), .orange)
        case .off: (tr("Stopped", "已停止"), .secondary)
        case .starting: (tr("Starting…", "正在启动…"), .secondary)
        case .running: (tr("Running on this Mac", "正在本机运行"), .green)
        case .external: (tr("Using the host already running at \(AppSettings.hostURL.absoluteString)",
                            "使用 \(AppSettings.hostURL.absoluteString) 上已在运行的 host"), .green)
        case .failed(let why): (tr("Couldn't start: ", "无法启动：") + why, .red)
        }
        HStack {
            Text(text).foregroundStyle(color)
            Spacer()
            if HostSupervisor.bundledHost != nil {
                Button(tr("Show Log", "查看日志")) { NSWorkspace.shared.open(HostSupervisor.logURL) }
            }
        }
        Text(tr("The host runs on this Mac, inside OpenVoice: nothing leaves the device. Its models still run separately for now (host/workers/start_local.sh); see the Model tab.",
                "host 在本机运行，内置于 OpenVoice：数据不出设备。目前它的模型仍需单独启动（host/workers/start_local.sh），见「模型」标签页。"))
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
