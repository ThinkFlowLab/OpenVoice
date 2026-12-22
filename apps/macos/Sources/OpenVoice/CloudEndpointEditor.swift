import SwiftUI

/// A request ID belongs to one connection edit or refresh, even if the same URL and key come back later.
struct ModelDiscoveryState {
    let id = UUID()
    private(set) var result: Result<[String], CloudModels.Failure>?

    func request(connectionReady: Bool) -> UUID? {
        connectionReady && result == nil ? id : nil
    }

    mutating func finish(_ result: Result<[String], CloudModels.Failure>, for id: UUID) {
        guard self.id == id, !Task.isCancelled else { return }
        self.result = result
    }

    static func matching(_ ids: [String], search: String) -> [Data] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return ids.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }.map { Data($0.utf8) }
    }
}

struct CloudEndpointEditor: View {
    private enum ConnectionField: Hashable { case url, key }
    private let stage: Stage
    private let close: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @FocusState private var focus: ConnectionField?
    @State private var draft: EndpointDraft
    @State private var discovery = ModelDiscoveryState()
    @State private var search = ""
    @State private var exactModelID: Data?
    @State private var saveError: String?

    init(stage: Stage, close: @escaping () -> Void) {
        self.stage = stage
        self.close = close
        let saved = StageEndpoints.shared.endpoints[stage]
        _draft = State(initialValue: EndpointDraft(saved: saved, key: saved == nil ? "" : Keychain.get(for: stage) ?? ""))
        _exactModelID = State(initialValue: saved.map { Data($0.model.utf8) })
    }

    var body: some View {
        let url = draft.url, key = draft.key
        let base = StageEndpoints.baseURL(url, hasKey: !key.isEmpty)
        let request = discovery.request(connectionReady: base != nil && focus == nil)
        VStack(alignment: .leading, spacing: 8) {
            TextField(tr("API base URL", "API 基础 URL"), text: connectionField(\.url), prompt: Text("https://api.example.com"))
                .focused($focus, equals: .url)
            SecureField(tr("API key (optional)", "API 密钥（可选）"), text: connectionField(\.key))
                .focused($focus, equals: .key)
            Text(tr("Use an OpenAI-compatible API base, such as https://api.example.com. A trailing /v1 is optional. Remote API keys require HTTPS.",
                    "请填写兼容 OpenAI 的 API 基础 URL，例如 https://api.example.com，末尾可带 /v1。远程服务器使用密钥时须用 HTTPS。"))
                .font(.caption).foregroundStyle(.secondary)
            if let base {
                Text("GET \(base.absoluteString)/v1/models\nPOST \(base.absoluteString)/v1/chat/completions")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                TextField(tr("Model ID", "模型 ID"), text: $draft.model)
                Button(tr("Refresh", "刷新")) {
                    discovery = ModelDiscoveryState()
                    focus = nil
                }
                .disabled(base == nil)
            }
            modelList(loading: request != nil)
            Text(tr("Listing uses the draft server and key. A listed model may lack chat support. Saving restarts the host.",
                    "模型列表使用草稿中的服务器和密钥获取。列出的模型可能不支持聊天补全。保存后会重启 Host。"))
                .font(.caption).foregroundStyle(.secondary)
            if let base, let server = StageEndpoints.check(url: base.absoluteString, hasKey: !key.isEmpty), !server.local {
                Toggle(isOn: $draft.consent) {
                    Text(tr("Send \(stage.sends) off this Mac to \(server.host). That server’s terms apply.",
                            "同意将\(stage.sends)从本机发送到 \(server.host)，并适用该服务器的条款。"))
                }
                .toggleStyle(.checkbox)
            }
            if let saveError { Text(saveError).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(tr("Cancel", "取消"), role: .cancel) { dismiss() }
                Button(tr("Save", "保存")) {
                    saveError = StageEndpoints.shared.set(stage, url: draft.url, model: draft.model, key: draft.key,
                                                          consent: draft.consent,
                                                          exactModelID: exactModelID)
                    if saveError == nil { dismiss() }
                }
            }
        }
        .onSubmit { focus = nil }
        .onChange(of: Data(draft.model.utf8)) { saveError = nil }
        .onChange(of: draft.consent) { saveError = nil }
        .task(id: request) {
            guard let request, request == discovery.id, focus == nil, !Task.isCancelled else { return }
            do throws(CloudModels.Failure) {
                let ids = try await CloudModels.discover(url: url, key: key)
                discovery.finish(.success(ids), for: request)
            } catch {
                discovery.finish(.failure(error), for: request)
            }
        }
    }

    private func connectionField(_ field: WritableKeyPath<EndpointDraft, String>) -> Binding<String> {
        Binding(get: { draft[keyPath: field] }, set: { value in
            guard value != draft[keyPath: field] else { return }
            draft[keyPath: field] = value
            discovery = ModelDiscoveryState()
            search = ""
            saveError = nil
        })
    }

    private func dismiss() {
        discovery = ModelDiscoveryState()
        close()
    }

    @ViewBuilder private func modelList(loading: Bool) -> some View {
        switch discovery.result {
        case .success(let ids)?:
            let matches = ModelDiscoveryState.matching(ids, search: search)
            TextField(tr("Search models", "搜索模型"), text: $search)
            if matches.isEmpty {
                Text(tr("No matching models.", "没有匹配的模型。")).font(.caption)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(matches, id: \.self) { id in
                            let model = String(decoding: id, as: UTF8.self)
                            Button(model) {
                                draft.model = model
                                exactModelID = id
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
        case .failure(let failure)?:
            Text(message(for: failure)).font(.caption)
        case nil:
            if loading { ProgressView(tr("Loading models…", "正在加载模型…")).controlSize(.small) }
        }
    }

    private func message(for failure: CloudModels.Failure) -> String {
        switch failure {
        case .invalidURL: tr("Enter a valid API base URL.", "请输入有效的 API 基础 URL。")
        case .invalidKey: tr("Check the API key format.", "请检查 API 密钥的格式。")
        case .authentication: tr("The server rejected the credentials.", "服务器拒绝了凭据。")
        case .unsupported: tr("This server does not support model listing.", "此服务器不支持列出模型。")
        case .rateLimited: tr("Too many requests. Try Refresh in a moment.", "请求过于频繁，请稍后刷新。")
        case .network: tr("The server could not be reached or timed out.", "无法连接服务器，或请求超时。")
        case .invalidResponse: tr("The server returned an invalid model list.", "服务器返回了无效的模型列表。")
        case .emptyList: tr("The server listed no models.", "服务器未列出任何模型。")
        case .redirected: tr("The server redirected the request. Check the base URL.", "服务器重定向了请求，请检查基础 URL。")
        case .server(let status): tr("The server returned HTTP \(status).", "服务器返回 HTTP \(status)。")
        case .cancelled: tr("Model discovery was cancelled.", "模型发现已取消。")
        }
    }
}
