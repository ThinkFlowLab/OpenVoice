import SwiftUI

/// The Model tab: which models the local host runs behind each stage, and
/// the one model choice that is a per-request toggle, `options.speed`.
/// Which models run is otherwise fixed when the host starts
/// (host/router/__init__.py reads OPENVOICE_ASR_MODEL etc. from the
/// environment); there is no API to swap them, only a host restart.
struct ModelsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var host = HostStatus.shared
    @ObservedObject private var supervisor = HostSupervisor.shared
    @ObservedObject private var notesAndTools = NotesAndTools.shared

    var body: some View {
        Form {
            if HostSupervisor.bundledRuntime != nil {
                Section(tr("Models on this Mac", "本机模型")) {
                    modelRow(.asr, name: tr("ASR model", "ASR 模型"), detail: "Qwen3-ASR 1.7B · 4.7 GB")
                    modelRow(.llm, name: tr("LLM model", "LLM 模型"), detail: "Qwen3 4B Instruct, 4-bit · 2.3 GB")
                    if notesAndTools.notesActive {
                        modelRow(.embed, name: tr("Notes model", "笔记模型"), detail: "Qwen3 Embedding 0.6B · 1.2 GB")
                    }
                    Text(tr("Downloaded once from Hugging Face, then everything runs on this Mac. The ASR model is needed to dictate; the LLM model cleans up, translates and answers.",
                            "从 Hugging Face 下载一次，之后全部在本机运行。听写需要 ASR 模型；整理、翻译和回答需要 LLM 模型。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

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
                     : isLoading("asr_fast")
                     ? tr("The fast speech model is loading into memory, as at every launch; Fast can be chosen in a moment.",
                          "快速语音模型正在加载到内存（每次启动都会加载），稍后即可选择「快速」。")
                     : host.fastConfigured
                     ? tr("The host's fast speech model isn't answering, so Accurate is used.",
                          "host 的快速语音模型没有响应，所以使用精确模式。")
                     : tr("This host wasn't started with a fast speech model (OPENVOICE_ASR_FAST_URL), so only Accurate is available.",
                          "这个 Host 启动时没有配置快速语音模型（OPENVOICE_ASR_FAST_URL），所以目前只能用精确模式。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                fastModel
            }

            Section(tr("Backend status", "后端状态")) {
                if let health = host.health {
                    ForEach(health.backends.sorted(by: { $0.key < $1.key }), id: \.key) { key, backend in
                        HStack {
                            if !backend.ok && isLoading(key) {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: backend.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(backend.ok ? .green : .red)
                            }
                            Text(label(for: key) + (!backend.ok && isLoading(key) ? tr(" — loading…", " — 加载中…") : ""))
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

    /// A model the user downloads: its state, and Download, its progress or Try Again.
    @ViewBuilder private func modelRow(_ service: HostSupervisor.Service, name: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                switch supervisor.states[service] {
                case .downloading:
                    Button(tr("Cancel", "取消")) { supervisor.cancelDownload(service) }
                case .failed where supervisor.canDownload(service):
                    Button(tr("Try Again", "重试")) { supervisor.download(service) }
                case _ where supervisor.canDownload(service):
                    Button(tr("Download", "下载")) { supervisor.download(service) }
                case .starting:
                    Text(tr("Loading…", "加载中…")).font(.caption).foregroundStyle(.secondary)
                case .running, .external:
                    Label(tr("Ready", "已就绪"), systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                default:
                    EmptyView()
                }
            }
            if supervisor.states[service] == .downloading {
                let transfer = supervisor.downloads[service] ?? .init()
                if transfer.total > 0 {
                    ProgressView(value: Double(transfer.done), total: Double(transfer.total))
                    Text(gigabytes(transfer.done) + " / " + gigabytes(transfer.total))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    ProgressView().progressViewStyle(.linear)
                    Text(tr("Starting the download…", "正在开始下载…")).font(.caption).foregroundStyle(.secondary)
                }
            } else if case .failed(let why) = supervisor.states[service] {
                Text(why).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1e9)
    }

    /// Installing the fast speech model, when this Mac doesn't have it yet.
    @ViewBuilder private var fastModel: some View {
        if supervisor.states[.asrFast] == .installing {
            HStack {
                ProgressView().controlSize(.small)
                Text(tr("Installing the fast speech model, about a minute…",
                        "正在安装快速语音模型，约需一分钟…"))
                    .font(.caption)
            }
        } else if supervisor.canInstallFastModel {
            HStack {
                Text(tr("The fast speech model isn't installed. It is built on this Mac from the speech model, without downloading anything, and takes 2.1 GB.",
                        "快速语音模型尚未安装。它由语音模型在本机构建，不用下载，占用 2.1 GB。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("Install Fast Model", "安装快速模型")) { supervisor.installFastModel() }
            }
        } else if case .failed(let why) = supervisor.states[.asrFast] {
            Text(tr("Fast speech model: ", "快速语音模型：") + why)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    /// Whether the app is still loading the model behind a /v1/health
    /// backend: loaded again at every launch, so not answering yet.
    private func isLoading(_ key: String) -> Bool {
        let service: HostSupervisor.Service? = switch key {
        case "asr": .asr
        case "asr_fast": .asrFast
        case "llm": .llm
        case "embed": .embed
        default: nil
        }
        return service.map { supervisor.states[$0] == .starting } ?? false
    }

    private func label(for key: String) -> String {
        switch key {
        case "asr": return tr("Speech recognition (ASR)", "语音识别（ASR）")
        case "asr_fast": return tr("Speech recognition (fast)", "语音识别（快速）")
        case "llm": return tr("Language model (LLM)", "语言模型（LLM）")
        case "mt": return tr("Translation model (MT)", "翻译模型（MT）")
        case "embed": return tr("Notes model (embeddings)", "笔记模型（向量）")
        default: return key
        }
    }
}
