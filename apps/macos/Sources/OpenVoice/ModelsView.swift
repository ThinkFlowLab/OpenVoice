import SwiftUI

/// "Model" tab — shows which models the local host is actually running
/// behind each stage, and the one model choice that's a genuine per-request
/// toggle: Options.speed (host/sessions/options.py). Which models run each
/// stage is otherwise fixed when the host process starts (host/router/
/// __init__.py reads OPENVOICE_ASR_MODEL etc. from the environment) — there's
/// no runtime API to swap those, only a host restart with different env vars.
struct ModelsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var health: HostClient.HealthInfo?
    @State private var errorText = ""

    private var fastAvailable: Bool {
        health?.backends["asr_fast"] != nil
    }

    var body: some View {
        Form {
            Section(tr("Speed", "速度")) {
                Picker(tr("Speech recognition speed", "语音识别速度"), selection: $settings.speedPreference) {
                    Text(tr("Accurate", "精确")).tag("accurate")
                    Text(tr("Fast", "快速")).tag("fast")
                }
                .pickerStyle(.radioGroup)
                .disabled(!fastAvailable)

                Text(fastAvailable
                     ? tr("Fast uses a smaller, 4-bit speech model for lower latency; Accurate uses the full model. Applies to Transcribe, Translate, and Agent.",
                          "快速使用更小的 4-bit 语音模型以降低延迟；精确使用完整模型。对转写、翻译、Agent 均生效。")
                     : tr("This host wasn't started with a fast speech model (OPENVOICE_ASR_FAST_URL), so only Accurate is available.",
                          "这个 Host 启动时没有配置快速语音模型（OPENVOICE_ASR_FAST_URL），所以目前只能用精确模式。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(tr("Backend status", "后端状态")) {
                if let health {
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
                } else if !errorText.isEmpty {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(tr("Checking…", "检查中…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button(tr("Refresh", "刷新")) { Task { await refresh() } }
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
        .onAppear { Task { await refresh() } }
    }

    private func label(for key: String) -> String {
        switch key {
        case "asr": return tr("Speech recognition (ASR)", "语音识别（ASR）")
        case "asr_fast": return tr("Speech recognition (fast)", "语音识别（快速）")
        case "llm": return tr("Language model (LLM)", "语言模型（LLM）")
        case "mt": return tr("Translation", "翻译")
        default: return key
        }
    }

    private func refresh() async {
        do {
            health = try await HostClient().fetchHealth()
            errorText = ""
        } catch {
            errorText = tr("Couldn't reach the host: ", "无法连接 Host：") + error.localizedDescription
        }
    }
}
