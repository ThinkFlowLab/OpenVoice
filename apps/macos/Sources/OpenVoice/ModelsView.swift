import SwiftUI

/// The Model tab: which models the local host runs behind each stage, and
/// the one model choice that is a per-request toggle, `options.speed`.
/// Which models run is otherwise fixed when the host starts
/// (host/router/__init__.py reads OPENVOICE_ASR_MODEL etc. from the
/// environment); there is no API to swap them, only a host restart.
struct ModelsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var host = HostStatus.shared

    var body: some View {
        Form {
            Section(tr("Speed", "速度")) {
                Picker(tr("Speech recognition speed", "语音识别速度"), selection: $settings.speechSpeed) {
                    Text(tr("Accurate", "精确")).tag(SpeechSpeed.accurate)
                    Text(tr("Fast", "快速")).tag(SpeechSpeed.fast)
                }
                .pickerStyle(.radioGroup)
                .disabled(!host.fastAvailable)

                Text(host.fastAvailable
                     ? tr("Fast uses the host's smaller speech model for lower latency; Accurate uses the full model.",
                          "快速使用 host 的较小语音模型以降低延迟；精确使用完整模型。")
                     : host.fastConfigured
                     ? tr("The host's fast speech model isn't answering, so Accurate is used.",
                          "host 的快速语音模型没有响应，所以使用精确模式。")
                     : tr("This host wasn't started with a fast speech model (OPENVOICE_ASR_FAST_URL), so only Accurate is available.",
                          "这个 Host 启动时没有配置快速语音模型（OPENVOICE_ASR_FAST_URL），所以目前只能用精确模式。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Backend status", "后端状态")) {
                if let health = host.health {
                    ForEach(health.backends.sorted(by: { $0.key < $1.key }), id: \.key) { key, backend in
                        HStack {
                            Image(systemName: backend.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(backend.ok ? .green : .red)
                            Text(label(for: key))
                            Spacer()
                            Text(backend.model ?? "—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let error = host.error {
                    Text(tr("Couldn't reach the host: ", "无法连接 Host：") + error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(tr("Checking…", "检查中…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button(tr("Refresh", "刷新")) { Task { await host.refresh() } }
            }

            Section(tr("Changing models", "更换模型")) {
                Text(tr("Which model runs each stage (ASR/LLM/translation) is fixed when the host starts, via host/workers/start_local.sh and the OPENVOICE_ASR_MODEL / OPENVOICE_LLM_MODEL / OPENVOICE_MT_MODEL environment variables (see host/router/__init__.py). To switch to a different model, stop the host, change the variable, and restart it — there's no in-app switch for that.",
                        "每个阶段（ASR/LLM/翻译）使用的模型在 Host 启动时就已固定，由 host/workers/start_local.sh 以及 OPENVOICE_ASR_MODEL / OPENVOICE_LLM_MODEL / OPENVOICE_MT_MODEL 环境变量决定（见 host/router/__init__.py）。要换成别的模型，需要先停止 Host、修改环境变量后再重启——应用内没有切换入口。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 360)
        .task { await host.refresh() }
    }

    private func label(for key: String) -> String {
        switch key {
        case "asr": return tr("Speech recognition (ASR)", "语音识别（ASR）")
        case "asr_fast": return tr("Speech recognition (fast)", "语音识别（快速）")
        case "llm": return tr("Language model (LLM)", "语言模型（LLM）")
        case "mt": return tr("Translation model (MT)", "翻译模型（MT）")
        default: return key
        }
    }
}
