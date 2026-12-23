import SwiftUI

/// Rows of listed models shown at most; a server with hundreds is narrowed by typing.
let modelRowsLimit = 12

/// The models of the server an inline editor is drafting, and what became of the last request to it. Nothing here
/// is saved: the draft is, by Save, through StageEndpoints.set.
@MainActor
final class ModelListing: ObservableObject {
    typealias Transport = @Sendable (_ url: String, _ key: String) async throws -> [String]

    @Published private(set) var models: [String]?
    @Published private(set) var failure: CloudModels.Failure?
    @Published private(set) var loading = false
    /// The connection the last request went to; it isn't asked again unless the user refreshes.
    private var requested: String?
    /// Counts requests, so one that ends after the server or the key changed is dropped.
    private var generation = 0

    /// Lists the models of `base` with the draft `key`. The answer shows only if nothing changed while it was
    /// on its way; a cancelled request shows nothing.
    func load(base: URL, key: String, refresh: Bool = false,
              transport: Transport = { try await CloudModels.discover(url: $0, key: $1).ids }) async {
        let connection = base.absoluteString + "\n" + key
        if !refresh, requested == connection { return }
        requested = connection
        generation += 1
        let id = generation
        loading = true
        let answer: Result<[String], CloudModels.Failure>
        do {
            answer = .success(try await transport(base.absoluteString, key))
        } catch let caught as CloudModels.Failure {
            answer = .failure(caught)
        } catch {
            answer = .failure(.network)
        }
        guard id == generation else { return }
        loading = false
        switch answer {
        case .success(let listed): models = listed; failure = nil
        case .failure(.cancelled): break
        case .failure(let why): models = nil; failure = why
        }
    }

    /// The user changed the server or the key: what was listed is stale, and an answer on its way isn't shown.
    func invalidate() {
        generation += 1
        requested = nil
        loading = false
        models = nil
        failure = nil
    }

    /// The rows offered for the model field's `typed` text: every listed model while nothing is typed or the text
    /// is one of them, else the models containing it.
    nonisolated static func matching(_ models: [String], typed: String, limit: Int = modelRowsLimit) -> [String] {
        let whole = typed.isEmpty || models.contains(typed)
        return Array((whole ? models : models.filter { $0.localizedCaseInsensitiveContains(typed) }).prefix(limit))
    }
}

extension CloudModels.Failure {
    /// What went wrong with the listing and what to do about it; a cancelled request has nothing to say.
    @MainActor var explanation: String? {
        switch self {
        case .invalidURL: tr("This isn't a valid server address.", "服务器地址无效。")
        case .invalidKey: tr("The API key has a character a request can't carry, such as a line break.", "API 密钥含有请求无法携带的字符，例如换行。")
        case .authentication: tr("The server refused the request (401 or 403): the API key may be missing or wrong.", "服务器拒绝了请求（401 或 403）：API 密钥可能缺失或有误。")
        case .unsupported: tr("This server doesn't list its models (404 or 405). Enter the model ID as the server names it.", "该服务器不提供模型列表（404 或 405）。请按服务器上的名称输入模型 ID。")
        case .rateLimited: tr("The server asks to wait (429). Try Refresh in a minute.", "服务器要求稍后再试（429），请一分钟后再刷新。")
        case .network: tr("Couldn't reach the server. Check its address and this Mac's connection, then Refresh.", "无法连接服务器。请检查地址和本机网络，然后刷新。")
        case .invalidResponse: tr("The server's answer isn't an OpenAI model list. Enter the model ID yourself.", "服务器的响应不是 OpenAI 模型列表，请手动输入模型 ID。")
        case .emptyList: tr("The server lists no models. Enter the model ID yourself.", "服务器没有列出任何模型，请手动输入模型 ID。")
        case .redirected: tr("The server asked to go elsewhere. OpenVoice doesn't follow that with a key: enter the server's final address.", "服务器要求跳转到其他地址。OpenVoice 不会带着密钥跳转，请填写该服务器的最终地址。")
        case .server(let code): tr("The server answered \(code). Try Refresh.", "服务器返回 \(code)，请重试刷新。")
        case .cancelled: nil
        }
    }
}

/// The server, key and model of the text model or translation stage, edited in place under its row and saved only
/// by Save; Cancel drops the draft. The server's models are listed once its address and key are entered, to pick
/// from or to type over.
struct InlineEndpointEditor: View {
    let stage: Stage
    /// Closes the editor, which drops the draft.
    let close: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var listing = ModelListing()
    @State private var draft: EndpointDraft
    @State private var error: String?
    @FocusState private var focused: Field?
    private enum Field { case url, key, model }

    init(stage: Stage, close: @escaping () -> Void) {
        self.stage = stage
        self.close = close
        let saved = StageEndpoints.shared.endpoints[stage]
        _draft = State(initialValue: EndpointDraft(saved: saved, key: saved != nil ? Keychain.get(for: stage) ?? "" : ""))
    }

    private var base: URL? { StageEndpoints.baseURL(draft.url, hasKey: !draft.key.isEmpty) }
    private var server: (host: String, local: Bool)? {
        base.flatMap { StageEndpoints.check(url: $0.absoluteString, hasKey: !draft.key.isEmpty) }
    }
    private var rows: [String] { ModelListing.matching(listing.models ?? [], typed: draft.model) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(tr("API Base URL", "API 基础 URL")) {
                TextField("", text: $draft.url, prompt: Text("https://api.example.com"))
                    .focused($focused, equals: .url)
                    .onSubmit { fetch() }
            }
            LabeledContent(tr("API key (if it needs one)", "API 密钥（如需要）")) {
                SecureField("", text: $draft.key)
                    .focused($focused, equals: .key)
                    .onSubmit { fetch() }
            }
            Text(help).font(.caption).foregroundStyle(.secondary)
            if let server, !server.local {
                Toggle(isOn: $draft.consent) {
                    Text(tr("Send \(stage.sends) to \(server.host). It leaves this Mac, and that server's own terms apply.",
                            "把\(stage.sends)发送到 \(server.host)。这些内容会离开本机，并适用该服务器自己的条款。"))
                }
                .toggleStyle(.checkbox)
            }
            HStack {
                LabeledContent(tr("Model", "模型")) {
                    TextField("", text: $draft.model, prompt: Text(tr("Type an ID or pick one below", "输入 ID，或在下方选择")))
                        .focused($focused, equals: .model)
                }
                if listing.loading { ProgressView().controlSize(.small) }
                Button(tr("Refresh", "刷新")) { fetch(true) }.disabled(base == nil || listing.loading)
            }
            ForEach(rows, id: \.self) { id in
                Button { draft.model = id } label: {
                    HStack {
                        Text(id).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if id == draft.model { Image(systemName: "checkmark") }
                    }
                }
                .buttonStyle(.plain)
            }
            if let models = listing.models, models.count > rows.count {
                Text(tr("\(models.count) models on this server; \(rows.count) shown. Type in Model to narrow them.",
                        "该服务器有 \(models.count) 个模型，显示 \(rows.count) 个。请在「模型」中输入以筛选。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let why = listing.failure?.explanation { Text(why).font(.caption).foregroundStyle(.red) }
            HStack {
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else {
                    Text(tr("The host restarts to use it.", "Host 会重启以使用新设置。")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("Cancel", "取消"), role: .cancel) { close() }
                Button(tr("Save", "保存")) { save() }
            }
        }
        .task { fetch() }
        .onChange(of: draft.url) { _, _ in listing.invalidate() }
        .onChange(of: draft.key) { _, _ in listing.invalidate() }
        // Leaving both of the server and key fields means they are entered: list the models.
        .onChange(of: focused) { _, now in if now != .url && now != .key { fetch() } }
    }

    /// The API the server must answer, and the paths the entered base URL leads to.
    private var help: String {
        let what = stage == .llm ? tr("the text model", "文本模型") : tr("translation", "翻译")
        return tr("An OpenAI-compatible server: it answers POST /v1/chat/completions. Enter its base URL without /v1; a pasted /v1 is removed. The key stays in your keychain.",
                  "任何兼容 OpenAI 的服务器：它需要响应 POST /v1/chat/completions。请填写不含 /v1 的基础 URL；粘贴时带 /v1 也会被去掉。密钥保存在钥匙串中。")
            + (base.map { tr(" Models are listed with GET \($0)/v1/models, and \(what) runs with POST \($0)/v1/chat/completions. A listed model may still not answer chat requests.",
                             "模型列表通过 GET \($0)/v1/models 获取，\(what)通过 POST \($0)/v1/chat/completions 运行。列出的模型仍可能不响应对话请求。") } ?? "")
    }

    private func save() {
        // An ID the server listed, or the one already saved, is kept as the server names it; typed text is trimmed.
        let named = listing.models?.contains(draft.model) == true
            || StageEndpoints.shared.endpoints[stage]?.model == draft.model
        error = StageEndpoints.shared.set(stage, url: draft.url, model: draft.model, key: draft.key, consent: draft.consent,
                                          exactModelID: named ? Data(draft.model.utf8) : nil)
        if error == nil { close() }
    }

    /// Lists the models of the server entered so far, when its address is valid.
    private func fetch(_ refresh: Bool = false) {
        guard let base else { return }
        Task { await listing.load(base: base, key: draft.key, refresh: refresh) }
    }
}
