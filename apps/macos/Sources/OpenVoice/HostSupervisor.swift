import AppKit
import Darwin

/// Runs the host bundled in the app (Contents/Resources/host, from
/// scripts/bundle-host.sh): started at launch on `AppSettings.hostURL`,
/// started again if it exits, stopped when the app quits. A host already
/// answering there, such as one started from the sources, is used instead.
@MainActor
final class HostSupervisor: ObservableObject {
    static let shared = HostSupervisor()

    enum State: Equatable {
        case off
        case starting
        /// The bundled host answers.
        case running
        /// Another host already answers at the built-in address.
        case external
        case failed(String)
    }

    @Published private(set) var state: State = .off

    /// The bundled host, if this build has one.
    nonisolated static var bundledHost: URL? {
        guard let dir = Bundle.main.resourceURL?.appending(path: "host"),
              FileManager.default.isExecutableFile(atPath: dir.appending(path: "python/bin/python3").path)
        else { return nil }
        return dir
    }

    static let logURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/OpenVoice/host.log")
    private static let pidURL = FileManager.default.temporaryDirectory.appending(path: "dev.openvoice.host.pid")

    private var process: Process?
    private var exits: [Date] = []

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HostSupervisor.shared.stop() }
        }
    }

    /// Starts the bundled host. A build without one (scripts/build-app.sh
    /// without OPENVOICE_WITH_HOST) only looks for a host already running.
    func start() {
        guard process == nil, state != .external else { return }
        guard let host = Self.bundledHost else {
            Task { state = await Self.answers() ? .external : .off }
            return
        }
        Self.stopLeftover()
        exits = []
        Task { await start(host) }
    }

    func stop() {
        guard let process else { state = .off; return }
        self.process = nil
        process.terminate()
        // uvicorn closes its sessions and exits on SIGTERM; don't wait for long.
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline { usleep(50_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: Self.pidURL)
        state = .off
    }

    private func start(_ host: URL) async {
        state = .starting
        if await Self.answers() {
            state = .external
            await HostStatus.shared.refresh()
            return
        }
        guard process == nil else { return }
        let process = Process()
        process.executableURL = host.appending(path: "python/bin/python3")
        process.arguments = ["-s", "-m", "host.sessions"]
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONPATH"] = host.appending(path: "site-packages").path + ":" + host.appending(path: "src").path
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["OPENVOICE_PORT"] = String(AppSettings.hostURL.port ?? 8765)
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Self.logURL.path) {
            FileManager.default.createFile(atPath: Self.logURL.path, contents: nil)
        }
        let log = try? FileHandle(forWritingTo: Self.logURL)
        _ = try? log?.seekToEnd()
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { exited in
            Task { @MainActor in HostSupervisor.shared.exited(exited) }
        }
        do {
            try process.run()
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        self.process = process
        try? String(process.processIdentifier).write(to: Self.pidURL, atomically: true, encoding: .utf8)
        // The first start loads Python and the voice detector: a few seconds.
        for _ in 0..<60 where self.process === process {
            if await Self.answers() {
                state = .running
                await HostStatus.shared.refresh()
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if self.process === process { state = .failed(tr("It didn't answer within 30 s.", "30 秒内没有响应。")) }
    }

    private func exited(_ exited: Process) {
        guard exited === process else { return }
        process = nil
        let now = Date()
        exits = exits.filter { now.timeIntervalSince($0) < 60 } + [now]
        guard exits.count < 3, let host = Self.bundledHost else {
            state = .failed(tr("It keeps stopping.", "它反复退出。"))
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            await start(host)
        }
    }

    /// Whether a host answers at the built-in address.
    private static func answers() async -> Bool {
        let url = AppSettings.hostURL.appending(path: "v1/health")
        var request = URLRequest(url: url, timeoutInterval: 1)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return (try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse) != nil
    }

    /// Stops a bundled host that outlived an app that crashed, so it isn't
    /// taken for someone else's.
    private static func stopLeftover() {
        guard let text = try? String(contentsOf: pidURL, encoding: .utf8), let pid = pid_t(text) else { return }
        try? FileManager.default.removeItem(at: pidURL)
        var path = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0, isBundledPython(String(decoding: path.prefix(Int(length)), as: UTF8.self)) else { return }
        kill(pid, SIGTERM)
        usleep(500_000)
    }

    nonisolated static func isBundledPython(_ path: String) -> Bool {
        path.contains(".app/Contents/Resources/host/python/")
    }
}
