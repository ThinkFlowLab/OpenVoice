import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow
    @State private var selectedPreset: String = ""

    private var languagePresets: [(label: String, value: String)] {
        LanguagePreset.all + [(tr("Custom…", "自定义…"), "__custom__")]
    }

    var body: some View {
        Form {
            Section(tr("Hotkeys", "热键")) {
                Picker(tr("Transcribe", "转写"), selection: $settings.transcribeHotkeyOption) {
                    ForEach(transcribeHotkeyChoices) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Picker(tr("Translate", "翻译"), selection: $settings.translateHotkeyOption) {
                    ForEach(translateHotkeyChoices) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Picker(tr("Agent", "Agent"), selection: $settings.respondHotkeyOption) {
                    ForEach(respondHotkeyChoices) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Text(tr("Tap a key to start listening hands-free — no need to hold it. It keeps transcribing sentence by sentence as you pause between them, until you tap the same key again to stop. Transcribe pastes the raw transcript. Translate always translates it (see below) before pasting. Agent answers what you said instead of transcribing it, and pastes the answer. No two of these can be set to the same key.",
                        "按一下即可开始免提聆听，不需要按住。只要你停顿换气，它就会自动把刚说的那句识别并粘贴，然后继续听下一句，直到再按一次同一个键才停止。转写会直接粘贴原文；翻译会先翻译（见下方目标语言）再粘贴；Agent 会回答你说的内容而不是转写它，并粘贴回答。三个热键不能设成同一个键。"))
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
                    in: 200...2000,
                    step: 50
                )
                Text(tr("How long a pause has to be before the current sentence is considered finished, finalized, and pasted — applies to every hotkey. Shorter feels snappier but risks cutting off slow speakers mid-sentence; longer is more patient but adds latency before pasting. 200–2000 ms (the host's own limit).",
                        "说话停顿超过这个时长，就认为这句话说完了，立即识别并粘贴——对三个热键都生效。设得短响应更快，但说话慢的人容易被提前截断；设得长更耐心等待，但粘贴会慢一点。范围 200–2000 毫秒（host 本身的限制）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Translation", "翻译")) {
                Picker(tr("Translate to", "翻译目标语言"), selection: $selectedPreset) {
                    ForEach(languagePresets, id: \.value) { preset in
                        Text(preset.label).tag(preset.value)
                    }
                }
                .onChange(of: selectedPreset) { _, newValue in
                    if newValue != "__custom__" {
                        settings.targetLanguage = newValue
                    }
                }

                if selectedPreset == "__custom__" {
                    TextField(tr("Type a target language, e.g. Swahili", "输入目标语言，例如 Swahili"), text: $settings.targetLanguage)
                        .textFieldStyle(.roundedBorder)
                }

                Text(tr("The language the Translate hotkey above translates into.",
                        "上方「翻译」热键会把语音翻译成这个语言。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Host", "Host")) {
                TextField(tr("Host URL", "Host 地址"), text: $settings.hostBaseURL)
                    .textFieldStyle(.roundedBorder)
                Text(tr("Everything runs on this Mac (host/workers/start_local.sh starts the ASR/LLM model servers and the host) — nothing leaves the device. See the Model tab for backend status and which models are running.",
                        "一切都在本机运行（用 host/workers/start_local.sh 启动 ASR/LLM 模型服务和 host 本身），数据不出设备。后端状态和当前运行的模型见「模型」标签页。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Speaker Labels (Experimental)", "说话人分离（实验性）")) {
                SpeakerLabelsSection()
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
        .onAppear {
            selectedPreset = languagePresets.contains { $0.value == settings.targetLanguage }
                ? settings.targetLanguage
                : "__custom__"
        }
    }

    /// Excludes whatever the other two hotkeys are currently set to, so the
    /// user can't bind two features to the same physical key (which would
    /// fire multiple HotkeyManagers for the same press).
    private var transcribeHotkeyChoices: [HotkeyOption] {
        HotkeyOption.allCases.filter { $0 != settings.translateHotkeyOption && $0 != settings.respondHotkeyOption }
    }

    private var translateHotkeyChoices: [HotkeyOption] {
        HotkeyOption.allCases.filter { $0 != settings.transcribeHotkeyOption && $0 != settings.respondHotkeyOption }
    }

    private var respondHotkeyChoices: [HotkeyOption] {
        HotkeyOption.allCases.filter { $0 != settings.transcribeHotkeyOption && $0 != settings.translateHotkeyOption }
    }

}

/// Opt-in voice enrolment for host/sessions/speakers.py: record ~10s of
/// solo speech, POST it to /v1/speakers, and list/delete what's enrolled.
/// Labels are advisory only — this never gates any action.
private struct SpeakerLabelsSection: View {
    @ObservedObject private var settings = AppSettings.shared
    private let host = HostClient()
    private let recorder = AudioRecorder()

    @State private var enrolledSpeakers: [HostClient.EnrolledSpeaker] = []
    @State private var newName = ""
    @State private var recordingSecondsLeft: Int?
    @State private var statusText = ""

    private let enrollSeconds = 12

    var body: some View {
        Toggle(tr("Label who's speaking (local host only)", "标注说话人（仅本地 Host）"), isOn: $settings.enableSpeakerLabels)
            .onAppear { Task { await refresh() } }

        HStack {
            TextField(tr("Name", "姓名"), text: $newName)
                .textFieldStyle(.roundedBorder)
            Button(recordingSecondsLeft == nil ? tr("Record \(enrollSeconds)s & Enroll", "录 \(enrollSeconds) 秒并注册") : tr("Recording… \(recordingSecondsLeft!)s", "录音中…\(recordingSecondsLeft!)秒")) {
                Task { await enroll() }
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || recordingSecondsLeft != nil)
        }

        if !statusText.isEmpty {
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if enrolledSpeakers.isEmpty {
            Text(tr("No one enrolled yet — unenrolled voices still get an anonymous S1/S2/… label within a session.",
                    "还没有注册任何人——未注册的声音在一次会话内仍会标 S1/S2 等匿名编号。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(enrolledSpeakers) { speaker in
                HStack {
                    Text(speaker.name)
                    Spacer()
                    Button(tr("Remove", "删除"), role: .destructive) {
                        Task { await delete(speaker) }
                    }
                }
            }
        }

        Text(tr("Needs the local host running with OPENVOICE_SPEAKER_MODEL set (host/sessions/models/README.md). Only a voiceprint is stored on this Mac — the enrolment audio itself is discarded. Labels are shown in the overlay and history; they're never pasted into dictated text and never authorize anything.",
                "需要本地 Host 已启动并设置了 OPENVOICE_SPEAKER_MODEL（见 host/sessions/models/README.md）。只有声纹会保存在本机，注册用的音频本身会被丢弃。标注只会显示在悬浮窗和历史记录里，不会被粘贴进听写文本，也不用于授权任何操作。"))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func enroll() async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        statusText = ""
        do {
            try recorder.start()
            for remaining in stride(from: enrollSeconds, through: 1, by: -1) {
                recordingSecondsLeft = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            recordingSecondsLeft = nil
            guard let audioURL = recorder.stop() else {
                statusText = tr("Recording failed.", "录音失败。")
                return
            }
            defer { try? FileManager.default.removeItem(at: audioURL) }
            try await host.enrollSpeaker(name: name, audioFileURL: audioURL)
            newName = ""
            statusText = tr("Enrolled \(name).", "已注册 \(name)。")
            await refresh()
        } catch {
            recordingSecondsLeft = nil
            statusText = tr("Enrolment failed: ", "注册失败：") + error.localizedDescription
        }
    }

    private func delete(_ speaker: HostClient.EnrolledSpeaker) async {
        do {
            try await host.deleteEnrolledSpeaker(id: speaker.id)
            await refresh()
        } catch {
            statusText = tr("Couldn't remove \(speaker.name): ", "无法删除 \(speaker.name)：") + error.localizedDescription
        }
    }

    private func refresh() async {
        do {
            enrolledSpeakers = try await host.listEnrolledSpeakers()
        } catch {
            // Host unreachable or speaker labels not enabled server-side —
            // leave the list as-is rather than showing an alarming error
            // for what's an optional, experimental feature.
        }
    }
}
