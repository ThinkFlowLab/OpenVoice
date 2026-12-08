import AppKit
import Darwin

/// Runs what the app carries (scripts/bundle-host.sh, bundle-runtime.sh):
/// the host on `AppSettings.hostURL` and the model servers it uses, as
/// host/workers/start_local.sh starts them. Each is started at launch,
/// started again if it exits, and stopped when the app quits; one already
/// answering on its port, such as one started by hand, is used instead, the
/// host only once it shows it is an OpenVoice host.
@MainActor
final class HostSupervisor: ObservableObject {
    static let shared = HostSupervisor()

    enum Service: String, CaseIterable, Identifiable {
        case host, asr, asrFast, llm

        var id: String { rawValue }
        var port: Int {
            switch self {
            case .host: AppSettings.hostURL.port ?? 8765
            case .asr: 8100
            case .asrFast: 8103
            case .llm: 8101
            }
        }
        @MainActor var label: String {
            switch self {
            case .host: tr("Host", "Host")
            case .asr: tr("Speech model", "语音模型")
            case .asrFast: tr("Fast speech model", "快速语音模型")
            case .llm: tr("Text model", "文本模型")
            }
        }
        var logURL: URL { HostSupervisor.logDirectory.appending(path: "\(rawValue).log") }
        /// Loading a model takes a minute or more; the host, a few seconds.
        var readyTimeout: Duration { self == .host ? .seconds(30) : .seconds(300) }
    }

    enum State: Equatable {
        case off
        case starting
        /// Started by the app, and answering.
        case running
        /// Already answering on the port, not started by the app.
        case external
        /// Its model isn't on this Mac yet.
        case notDownloaded
        /// The fast speech model is being installed (installFastModel).
        case installing
        case failed(String)
    }

    @Published private(set) var states: [Service: State] = [:]
    /// The host's state.
    var state: State { states[.host] ?? .off }
    /// Whether the app may send audio to `AppSettings.hostURL`: only to an
    /// OpenVoice host, never to another program on the port.
    var hostIsUsable: Bool { state == .running || state == .external }

    nonisolated static let logDirectory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/OpenVoice")
    /// The models the app builds itself (the fast speech model).
    nonisolated static let modelDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/OpenVoice/models")

    /// The bundled host (with the Python everything runs on), if this build has one.
    nonisolated static var bundledHost: URL? {
        guard let dir = Bundle.main.resourceURL?.appending(path: "host"),
              FileManager.default.isExecutableFile(atPath: dir.appending(path: "python/bin/python3").path)
        else { return nil }
        return dir
    }

    /// The bundled model runtime's packages, if this build has them.
    nonisolated static var bundledRuntime: URL? {
        guard bundledHost != nil, let dir = Bundle.main.resourceURL?.appending(path: "runtime/site-packages"),
              FileManager.default.fileExists(atPath: dir.appending(path: "vllm").path)
        else { return nil }
        return dir
    }

    private var processes: [Service: Process] = [:]
    private var installer: Process?
    private var exits: [Service: [Date]] = [:]

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HostSupervisor.shared.stop() }
        }
    }

    /// Starts everything this build carries; a build without the host only
    /// looks for one already running.
    func start() {
        guard processes.isEmpty else { return }
        Self.stopLeftovers()
        exits = [:]
        for service in Service.allCases { Task { await start(service) } }
    }

    /// Stops what the app started, and anything left of it (vLLM's engine
    /// processes). It runs as the app quits, so it doesn't wait for vLLM's
    /// slow shutdown: whatever still runs after 2 s is killed (stopLeftovers),
    /// about 3 s in all.
    func stop() {
        let running = Array(processes.values)
        processes = [:]
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(2)
        while running.contains(where: \.isRunning) && Date() < deadline { usleep(100_000) }
        Self.stopLeftovers()
        for service in Service.allCases where states[service] == .running || states[service] == .starting {
            states[service] = .off
        }
    }

    private enum Launch: Equatable {
        case notBundled, notDownloaded
        case run(arguments: [String], environment: [String: String])
    }

    /// How to start `service`, as start_local.sh does.
    private func launch(_ service: Service) -> Launch {
        guard let host = Self.bundledHost else { return .notBundled }
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        if service == .host {
            environment["PYTHONPATH"] = host.appending(path: "site-packages").path + ":" + host.appending(path: "src").path
            environment["OPENVOICE_PORT"] = String(service.port)
            return .run(arguments: ["-s", "-m", "host.sessions"], environment: environment)
        }
        guard let runtime = Self.bundledRuntime else { return .notBundled }
        var paths = [runtime.path]
        // Downloads get a progress bar (#142 step 4), never a silent 7 GB.
        environment["HF_HUB_OFFLINE"] = "1"
        let model: String
        var extra: [String] = []
        switch service {
        case .host:
            return .notBundled
        case .asr, .asrFast:
            // Halves the speech servers' memory (start_local.sh).
            paths.append(host.appending(path: "src/host/workers/mlx_cache_profile").path)
            environment["OPENVOICE_MLX_CACHE_MIB"] = "128"
            if service == .asr {
                model = Self.speechModel
                guard Self.isDownloaded(model) else { return .notDownloaded }
            } else {
                guard FileManager.default.fileExists(atPath: Self.fastModel.appending(path: "model.safetensors").path)
                else { return .notDownloaded }
                model = Self.fastModel.path
                extra = ["--served-model-name", "Qwen3-ASR-1.7B-4bit"]
            }
        case .llm:
            model = "mlx-community/Qwen3-4B-Instruct-2507-4bit"
            guard Self.isDownloaded(model) else { return .notDownloaded }
            extra = ["--max-model-len", "4096", "--max-num-seqs", "1", "--kv-cache-memory-bytes", "1073741824",
                     "--enable-auto-tool-choice", "--tool-call-parser", "hermes"]
        }
        environment["PYTHONPATH"] = paths.joined(separator: ":")
        return .run(arguments: ["-s", "-m", "vllm.entrypoints.cli.main", "serve", model,
                                "--host", "127.0.0.1", "--port", String(service.port)] + extra,
                    environment: environment)
    }

    private func start(_ service: Service) async {
        guard processes[service] == nil else { return }
        states[service] = .starting
        switch await Self.probe(service) {
        case .ours:
            states[service] = .external
            await HostStatus.shared.refresh()
            return
        case .other:
            states[service] = .failed(tr("Port \(service.port) is used by another program.",
                                         "\(service.port) 端口被其他程序占用。"))
            return
        case .nothing:
            break
        }
        let how = launch(service)
        guard let host = Self.bundledHost, case .run(let arguments, let environment) = how else {
            states[service] = how == .notDownloaded ? .notDownloaded : .off
            return
        }
        let process = Process()
        process.executableURL = host.appending(path: "python/bin/python3")
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let log = Self.openLog(service.logURL)
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { exited in
            Task { @MainActor in HostSupervisor.shared.exited(service, exited) }
        }
        do {
            try process.run()
        } catch {
            states[service] = .failed(error.localizedDescription)
            return
        }
        processes[service] = process
        let deadline = ContinuousClock.now + service.readyTimeout
        while processes[service] === process && ContinuousClock.now < deadline {
            if await Self.probe(service) == .ours {
                states[service] = .running
                await HostStatus.shared.refresh()
                return
            }
            try? await Task.sleep(for: .seconds(1))
        }
        if processes[service] === process {
            states[service] = .failed(tr("It didn't answer in time.", "没有及时响应。"))
        }
    }

    private func exited(_ service: Service, _ exited: Process) {
        guard exited === processes[service] else { return }
        processes[service] = nil
        let now = Date()
        let recent = (exits[service] ?? []).filter { now.timeIntervalSince($0) < 60 } + [now]
        exits[service] = recent
        guard recent.count < 3 else {
            states[service] = .failed(tr("It keeps stopping.", "它反复退出。"))
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            await start(service)
        }
    }

    /// Whether the fast speech model can be installed here: the bundled runtime
    /// and the speech model are, it isn't, and no server answers for it.
    var canInstallFastModel: Bool {
        switch states[.asrFast] {
        case .notDownloaded, .failed:
            installer == nil && Self.bundledRuntime != nil && Self.isDownloaded(Self.speechModel)
                && !FileManager.default.fileExists(atPath: Self.fastModel.appending(path: "model.safetensors").path)
        default:
            false
        }
    }

    /// Installs the fast speech model, built from the speech model as start_local.sh
    /// does (host/workers/quantize_asr.py: its decoder in 4 bits, about a
    /// minute, 2.1 GB), then starts its server.
    func installFastModel() {
        guard canInstallFastModel, installer == nil, let host = Self.bundledHost, let runtime = Self.bundledRuntime,
              let source = Self.snapshot(Self.speechModel) else { return }
        let process = Process()
        process.executableURL = host.appending(path: "python/bin/python3")
        process.arguments = ["-s", host.appending(path: "src/host/workers/quantize_asr.py").path,
                             source.path, Self.fastModel.path, "4"]
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONPATH"] = runtime.path
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = environment
        let log = Self.openLog(Service.asrFast.logURL)
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { done in
            Task { @MainActor in
                let supervisor = HostSupervisor.shared
                supervisor.installer = nil
                if done.terminationStatus == 0 {
                    await supervisor.start(.asrFast)
                } else {
                    supervisor.states[.asrFast] = .failed(tr("Couldn't install it; see the log.", "安装失败，请查看日志。"))
                }
            }
        }
        do {
            try process.run()
        } catch {
            states[.asrFast] = .failed(error.localizedDescription)
            return
        }
        installer = process
        states[.asrFast] = .installing
    }

    enum Probe { case nothing, ours, other }

    /// What answers on the service's port: for the host, an OpenVoice host
    /// only if its capabilities say so; for a model server, its model list.
    private static func probe(_ service: Service) async -> Probe {
        let url = URL(string: "http://127.0.0.1:\(service.port)/v1/\(service == .host ? "capabilities" : "models")")!
        var request = URLRequest(url: url, timeoutInterval: 1)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { return .nothing }
        guard status == 200 else { return .other }
        return service != .host || isOpenVoiceHost(data) ? .ours : .other
    }

    /// Whether `/v1/capabilities` came from an OpenVoice host: a JSON object
    /// with the API contract's version and the modes it serves.
    nonisolated static func isOpenVoiceHost(_ capabilities: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: capabilities) as? [String: Any],
              let contract = object["contract"] as? String, !contract.isEmpty,
              object["modes"] is [String]
        else { return false }
        return true
    }

    private static let speechModel = "Qwen/Qwen3-ASR-1.7B"
    private static let fastModel = modelDirectory.appending(path: "qwen3-asr-1.7b-q4")

    /// Whether a Hugging Face model is in the local cache, where
    /// start_local.sh's servers put it too.
    private static func isDownloaded(_ model: String) -> Bool { snapshot(model) != nil }

    /// The model's files in the Hugging Face cache, if they are all there.
    private static func snapshot(_ model: String) -> URL? {
        let snapshots = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/huggingface/hub")
            .appending(path: "models--" + model.replacingOccurrences(of: "/", with: "--") + "/snapshots")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: snapshots.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.map { snapshots.appending(path: $0) }.first(where: isComplete)
    }

    /// Whether a downloaded model has its config and every weights file. A
    /// download that stopped halfway has neither all of them nor, for a file
    /// still downloading, a link that resolves: its server would only fail.
    nonisolated static func isComplete(_ snapshot: URL) -> Bool {
        let exists = { (name: String) in FileManager.default.fileExists(atPath: snapshot.appending(path: name).path) }
        guard exists("config.json") else { return false }
        let index = snapshot.appending(path: "model.safetensors.index.json")
        guard let data = try? Data(contentsOf: index) else { return exists("model.safetensors") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let files = (object["weight_map"] as? [String: String]).map({ Set($0.values) }), !files.isEmpty
        else { return false }
        return files.allSatisfy(exists)
    }

    /// The most of a log kept: each is trimmed to its end when its service
    /// starts, so vLLM's output doesn't fill the disk.
    nonisolated static let logLimit = 5 << 20

    /// Keeps the last `limit` bytes of the file at `url`, if it is longer.
    nonisolated static func trim(_ url: URL, to limit: Int) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, size > limit,
              let file = try? FileHandle(forReadingFrom: url)
        else { return }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: UInt64(size - limit))) != nil, let tail = try? file.readToEnd() else { return }
        try? tail.write(to: url, options: .atomic)
    }

    private static func openLog(_ url: URL) -> FileHandle? {
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        trim(url, to: logLimit)
        let log = try? FileHandle(forWritingTo: url)
        _ = try? log?.seekToEnd()
        return log
    }

    /// Stops every process running this app's Python: what outlived an app
    /// that crashed, or vLLM's engine processes after their server stopped.
    private static func stopLeftovers() {
        guard let host = bundledHost else { return }
        let prefix = host.appending(path: "python").resolvingSymlinksInPath().path + "/"
        let me = getpid()
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let ours = pids.prefix(max(0, count)).filter { pid in
            guard pid > 0, pid != me else { return false }
            var path = [UInt8](repeating: 0, count: 4096)
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            return length > 0 && isPython(String(decoding: path.prefix(Int(length)), as: UTF8.self), under: prefix)
        }
        guard !ours.isEmpty else { return }
        ours.forEach { kill($0, SIGTERM) }
        usleep(1_000_000)
        ours.forEach { kill($0, SIGKILL) }
    }

    nonisolated static func isPython(_ path: String, under prefix: String) -> Bool {
        path.hasPrefix(prefix)
    }
}
