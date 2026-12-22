import AppKit

/// The Notes & tools settings, and what the built-in host gets from them:
/// the files and environment it reads at start-up (docs/reference.md,
/// "Notes folders" and "MCP tools and confirmations"). Everything is off by
/// default: notes read the user's files, web lookups send the question off
/// this Mac, and MCP servers are programs the host runs.
@MainActor
final class NotesAndTools: ObservableObject {
    static let shared = NotesAndTools()

    @Published var notesOn: Bool { didSet { save() } }
    /// Folder paths, at most `maxFolders` (the host's limit).
    @Published var folders: [String] { didSet { save() } }
    @Published var notesForAnswers: Bool { didSet { save() } }
    @Published var notesForDictation: Bool { didSet { save() } }
    /// The host's built-in weather and Wikipedia lookups (OPENVOICE_TOOLS).
    @Published var webLookups: Bool { didSet { save() } }
    /// The Mac tools server the host carries (host/mcp_servers/mac.py).
    @Published var macActions: Bool { didSet { save() } }

    /// Why the user's own servers file was left out, if it was.
    @Published private(set) var serversError: String?
    /// The host's `/v1/capabilities`, for the notes index and the MCP tools.
    @Published private(set) var capabilities: Capabilities?

    nonisolated static let maxFolders = 20
    nonisolated static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/OpenVoice")
    /// What the host reads as OPENVOICE_NOTES; written by the app.
    nonisolated static let notesFile = directory.appending(path: "notes.json")
    /// The user's own MCP servers, which they edit.
    nonisolated static let serversFile = directory.appending(path: "mcp-servers.json")
    /// What the host reads as OPENVOICE_MCP: the Mac server and the user's.
    nonisolated static let mcpFile = directory.appending(path: "mcp.json")
    /// Wikimedia's robot policy asks lookups to name a contact.
    nonisolated static let contact = "https://github.com/ThinkFlowLab/OpenVoice"

    /// Notes are read only with the switch on and a folder to read.
    var notesActive: Bool { notesOn && !folders.isEmpty }

    private enum Keys {
        static let notesOn = "notesOn", folders = "notesFolders", answers = "notesForAnswers"
        static let dictation = "notesForDictation", web = "webLookups", mac = "macActions"
    }

    private init() {
        let defaults = UserDefaults.standard
        notesOn = defaults.bool(forKey: Keys.notesOn)
        folders = defaults.stringArray(forKey: Keys.folders) ?? []
        notesForAnswers = defaults.object(forKey: Keys.answers) as? Bool ?? true
        notesForDictation = defaults.object(forKey: Keys.dictation) as? Bool ?? true
        webLookups = defaults.bool(forKey: Keys.web)
        macActions = defaults.bool(forKey: Keys.mac)
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(notesOn, forKey: Keys.notesOn)
        defaults.set(folders, forKey: Keys.folders)
        defaults.set(notesForAnswers, forKey: Keys.answers)
        defaults.set(notesForDictation, forKey: Keys.dictation)
        defaults.set(webLookups, forKey: Keys.web)
        defaults.set(macActions, forKey: Keys.mac)
        HostSupervisor.shared.applyNotesAndTools()
    }

    /// Asks for folders to add (a folder picker).
    func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = tr("Add", "添加")
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.map(\.path).filter { !folders.contains($0) }
        folders = Array((folders + added).prefix(Self.maxFolders))
    }

    /// Opens the user's MCP servers file in their editor, made first if missing.
    func editServers() {
        let file = Self.serversFile
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try? Data("{\n  \"mcpServers\": {}\n}\n".utf8).write(to: file)
        }
        NSWorkspace.shared.open(file)
    }

    /// Rereads the servers file; the host restarts if what it would run changed.
    func reloadServers() { HostSupervisor.shared.applyNotesAndTools() }

    /// What the host gets from these settings: its environment and the
    /// files it reads. Writes nothing (`write(_:)` does), so it can be
    /// compared with what a running host got. `python` and `pythonPath` run
    /// the bundled host's Mac server; without the bundled Python (a build
    /// with only the Rust host) it is left out.
    struct HostFiles: Equatable {
        var environment: [String: String] = [:]
        var notes: Data?
        var servers: Data?
    }

    func hostFiles(python: String?, pythonPath: String) -> HostFiles {
        var files = HostFiles()
        if notesActive {
            files.notes = Self.notesSettings(folders: folders, answers: notesForAnswers, dictation: notesForDictation)
            files.environment["OPENVOICE_NOTES"] = Self.notesFile.path
        }
        if webLookups {
            files.environment["OPENVOICE_TOOLS"] = "1"
            files.environment["OPENVOICE_CONTACT"] = Self.contact
        }
        let user = try? Data(contentsOf: Self.serversFile)
        let (servers, invalid) = Self.mcpServers(user: user, mac: macActions && python != nil, python: python ?? "",
                                                 pythonPath: pythonPath)
        serversError = invalid
            ? tr("Your servers file isn't valid JSON with an \"mcpServers\" object, so it was left out.",
                 "你的服务器文件不是含有 \"mcpServers\" 对象的有效 JSON，因此未被使用。")
            : nil
        if let servers {
            files.servers = servers
            files.environment["OPENVOICE_MCP"] = Self.mcpFile.path
        }
        return files
    }

    /// Writes the files the host reads. The host rereads the notes file when
    /// it changes; the servers file only when it starts.
    func write(_ files: HostFiles) {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if let notes = files.notes {
            try? notes.write(to: Self.notesFile, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: Self.notesFile)
        }
        if let servers = files.servers { try? servers.write(to: Self.mcpFile, options: .atomic) }
    }

    /// The notes settings file the host reads (host/notes.example.json).
    nonisolated static func notesSettings(folders: [String], answers: Bool, dictation: Bool) -> Data {
        let object: [String: Any] = ["folders": Array(folders.prefix(maxFolders)),
                                     "use_for": ["answers": answers, "dictation": dictation]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// The MCP file the host reads: the Mac server when `mac`, and the user's
    /// own servers (`{"mcpServers": {...}}`), whose entry wins on a shared
    /// name. Nil when there are no servers; an unreadable user file is left
    /// out, and `invalid` says so.
    nonisolated static func mcpServers(user: Data?, mac: Bool, python: String, pythonPath: String)
        -> (Data?, invalid: Bool) {
        var servers: [String: Any] = [:]
        if mac {
            servers["mac"] = ["command": python, "args": ["-s", "-m", "host.mcp_servers.mac"],
                              "env": ["PYTHONPATH": pythonPath, "PYTHONDONTWRITEBYTECODE": "1"]]
        }
        var invalid = false
        if let user {
            if let object = try? JSONSerialization.jsonObject(with: user) as? [String: Any],
               let own = object["mcpServers"] as? [String: Any] {
                servers.merge(own) { _, theirs in theirs }
            } else {
                invalid = true
            }
        }
        guard !servers.isEmpty else { return (nil, invalid) }
        let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.prettyPrinted, .sortedKeys])
        return (data, invalid)
    }

    // MARK: - What the host reports

    struct Capabilities: Decodable, Sendable {
        struct Notes: Decodable, Sendable {
            let enabled: Bool
            let files: Int?
            let passages: Int?
            let skipped: Int?
            let indexing: String?
        }
        struct Tools: Decodable, Sendable {
            let enabled: Bool
            let mcp: [String]
        }
        let notes: Notes?
        let tools: Tools?
    }

    func refresh() async {
        let url = HostAddress.httpURL(AppSettings.hostURL).appending(path: "v1/capabilities")
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            capabilities = nil
            return
        }
        capabilities = try? JSONDecoder().decode(Capabilities.self, from: data)
    }

    /// Asks the host to check the folders now (`POST /v1/notes/reindex`).
    func reindex() async {
        var request = URLRequest(url: HostAddress.httpURL(AppSettings.hostURL).appending(path: "v1/notes/reindex"))
        request.httpMethod = "POST"
        _ = try? await URLSession.shared.data(for: request)
        await refresh()
    }
}
