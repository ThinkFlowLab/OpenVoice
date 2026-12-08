import SwiftUI

/// The settings. Every change applies at once: the hotkey right away, the
/// rest from the next dictation session.
struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow
    /// The Host URL being typed: saved on Return or when the field loses
    /// focus, if it is a host URL; one not on this Mac is confirmed first.
    @State private var hostDraft = AppSettings.shared.hostBaseURL
    @State private var remoteToConfirm: URL?
    @FocusState private var hostFieldFocused: Bool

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
                HStack {
                    TextField(tr("Host URL", "Host 地址"), text: $hostDraft)
                        .textFieldStyle(.roundedBorder)
                        .focused($hostFieldFocused)
                        .onSubmit(applyHostDraft)
                        .onChange(of: hostFieldFocused) { _, focused in
                            if !focused { applyHostDraft() }
                        }
                    Button(tr("Apply", "应用"), action: applyHostDraft)
                        .disabled(!hostDraftIsNew)
                }
                if hostDraftIsNew {
                    // Clicking a toggle doesn't take focus from the field, so
                    // an address typed and left there would otherwise look in use.
                    Text(tr("Not applied yet: press Return or Apply. \(settings.hostURL.absoluteString) is still used.",
                            "尚未应用：按回车或点「应用」。目前仍使用 \(settings.hostURL.absoluteString)。"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if HostAddress.parse(hostDraft) == nil {
                    Text(tr("Not a host URL (http, https, ws or wss); \(settings.hostURL.absoluteString) is still used.",
                            "不是有效的 Host 地址（http、https、ws 或 wss）；仍使用 \(settings.hostURL.absoluteString)。"))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text(tr("Connects to \(HostAddress.listenURL(settings.hostURL).absoluteString)",
                        "连接到 \(HostAddress.listenURL(settings.hostURL).absoluteString)"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Text(hostCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        .alert(tr("Send microphone audio to \(remoteToConfirm?.host ?? "")?", "将麦克风音频发送到 \(remoteToConfirm?.host ?? "")？"),
               isPresented: Binding(get: { remoteToConfirm != nil }, set: { if !$0 { remoteToConfirm = nil } }),
               presenting: remoteToConfirm) { url in
            Button(tr("Send Audio There", "确认发送")) {
                settings.approvedRemoteHost = url.absoluteString
                settings.hostBaseURL = url.absoluteString
                hostDraft = url.absoluteString
            }
            Button(tr("Cancel", "取消"), role: .cancel) { hostDraft = settings.hostBaseURL }
        } message: { url in
            Text(HostAddress.isSecure(url)
                 ? tr("This host isn't on this Mac: while you dictate, your microphone audio is sent to it.",
                      "这个 host 不在本机：听写时，麦克风音频会发送给它。")
                 : tr("This host isn't on this Mac: while you dictate, your microphone audio is sent to it, unencrypted (use https or wss to encrypt it).",
                      "这个 host 不在本机：听写时，麦克风音频会以未加密方式发送给它（用 https 或 wss 可加密）。"))
        }
    }

    private var hostCaption: String {
        let start = tr("The OpenVoice host (python -m host.sessions; host/workers/start_local.sh starts its model servers).",
                       "OpenVoice host（python -m host.sessions 启动；host/workers/start_local.sh 启动它的模型服务）。")
        let place = HostAddress.isLoopback(settings.hostURL)
            ? start + " " + tr("It is on this Mac: nothing leaves the device.", "它在本机：数据不出设备。")
            : start + " " + tr("It is not on this Mac: microphone audio is sent to it.", "它不在本机：麦克风音频会发送给它。")
        return place + " " + tr("See the Model tab for backend status and which models are running.",
                                "后端状态和当前运行的模型见「模型」标签页。")
    }

    /// The field holds a valid host URL other than the one in use.
    private var hostDraftIsNew: Bool {
        HostAddress.parse(hostDraft).map { $0.absoluteString != settings.hostBaseURL } ?? false
    }

    /// Saves the typed Host URL if it is one; a host not on this Mac that
    /// wasn't confirmed before is confirmed first.
    private func applyHostDraft() {
        guard let url = HostAddress.parse(hostDraft) else { return }
        let text = url.absoluteString
        guard text != settings.hostBaseURL else { return }
        if HostAddress.isLoopback(url) || settings.approvedRemoteHost == text {
            settings.hostBaseURL = text
            hostDraft = text
        } else {
            remoteToConfirm = url
        }
    }
}
