import Foundation
import Testing
@testable import OpenVoice

struct NotesAndToolsTests {
    private func object(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The notes file has what host/sessions/notes.py validates: the folders
    /// (at most 20) and what they are used for.
    @Test func notesSettingsAreWhatTheHostReads() throws {
        let folders = (1...25).map { "/Users/me/Notes \($0)" }
        let settings = try object(NotesAndTools.notesSettings(folders: folders, answers: true, dictation: false))
        #expect((settings["folders"] as? [String]) == Array(folders.prefix(20)))
        let useFor = try #require(settings["use_for"] as? [String: Bool])
        #expect(useFor == ["answers": true, "dictation": false])
    }

    /// The Mac server runs on the bundled Python; the user's servers join it,
    /// theirs winning on a shared name; nothing at all means no file.
    @Test func mcpServersMergeTheMacServerAndTheUsers() throws {
        func servers(_ user: String?, mac: Bool) -> (Data?, invalid: Bool) {
            NotesAndTools.mcpServers(user: user.map { Data($0.utf8) }, mac: mac, python: "/App/python3", pythonPath: "/App/site:/App/src")
        }
        #expect(servers(nil, mac: false).0 == nil)
        #expect(servers(#"{"mcpServers": {}}"#, mac: false).0 == nil)

        let macOnly = try #require(try object(servers(nil, mac: true).0)["mcpServers"] as? [String: [String: Any]])
        #expect(macOnly["mac"]?["command"] as? String == "/App/python3")
        #expect(macOnly["mac"]?["args"] as? [String] == ["-s", "-m", "host.mcp_servers.mac"])
        #expect((macOnly["mac"]?["env"] as? [String: String])?["PYTHONPATH"] == "/App/site:/App/src")

        let user = #"{"mcpServers": {"files": {"url": "http://127.0.0.1:9000/mcp"}, "mac": {"command": "mine"}}}"#
        let both = servers(user, mac: true)
        #expect(!both.invalid)
        let merged = try #require(try object(both.0)["mcpServers"] as? [String: [String: Any]])
        #expect(Set(merged.keys) == ["files", "mac"])
        #expect(merged["mac"]?["command"] as? String == "mine")

        let broken = servers(#"{"mcpServers": "#, mac: true)
        #expect(broken.invalid)
        #expect(try object(broken.0)["mcpServers"] != nil)  // the Mac server still runs
        #expect(servers(#"["not", "servers"]"#, mac: false) == (nil, true))
    }

    @Test func theNotesModelIsTheHostsDefaultOnItsPort() {
        #expect(HostSupervisor.Service.embed.port == 8106)
        #expect(HostSupervisor.downloadable(.embed) == "Qwen/Qwen3-Embedding-0.6B")
    }
}
