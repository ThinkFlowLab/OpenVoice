import Foundation
import Testing
@testable import OpenVoice

struct HostSupervisorTests {
    /// A computer-use task keeps its whole history (for the prefix cache), so with computer use on the text model
    /// gets four times the context and a cache to match; everyone else keeps today's 4096 tokens and 1 GiB.
    @Test func theTextModelHasRoomForATaskOnlyWithComputerUseOn() {
        func value(_ args: [String], _ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        let off = HostSupervisor.textModelArguments(computerUse: false)
        let on = HostSupervisor.textModelArguments(computerUse: true)
        #expect(value(off, "--max-model-len") == "4096" && value(off, "--kv-cache-memory-bytes") == "1073741824")
        #expect(value(on, "--max-model-len") == "16384" && value(on, "--kv-cache-memory-bytes") == "4294967296")
        #expect(off.contains("--enable-auto-tool-choice") && on.contains("--enable-auto-tool-choice"))
        // With the talk window on, one worker runs the text model: it gets the same room.
        func talk(_ on: Bool) -> [String] {
            HostSupervisor.talkArguments(speech: "s", text: "t", voice: "v", host: "h", computerUse: on)
        }
        #expect(value(talk(false), "--context") == "4096" && value(talk(true), "--context") == "16384")
    }

    /// Transcribe waits only for speech; Translate and Agent for the text
    /// model too, since without it nothing is pasted.
    @Test func eachModeWaitsForTheModelsItNeeds() {
        #expect(HostSupervisor.needed(for: .transcribe, fast: false) == [.asr])
        #expect(HostSupervisor.needed(for: .transcribe, fast: true) == [.asrFast])
        #expect(HostSupervisor.needed(for: .translate, fast: false) == [.asr, .llm])
        #expect(HostSupervisor.needed(for: .respond, fast: true) == [.asrFast, .llm])
        // A stage sent to another server (Model tab) waits for no model on this Mac.
        #expect(HostSupervisor.needed(for: .transcribe, fast: false, elsewhere: [.asr]) == [])
        #expect(HostSupervisor.needed(for: .respond, fast: false, elsewhere: [.llm]) == [.asr])
        #expect(HostSupervisor.needed(for: .translate, fast: false, elsewhere: [.llm]) == [.asr, .llm])  // translation stays here
        #expect(HostSupervisor.needed(for: .translate, fast: false, elsewhere: [.asr, .mt]) == [])
    }

    @Test func aSessionWaitsUntilItsModelsAnswer() {
        let speech: [HostSupervisor.Service] = [.asr], both: [HostSupervisor.Service] = [.asr, .llm]
        #expect(HostSupervisor.wait(for: speech, in: [.asr: .starting]) == .loading(.asr))
        #expect(HostSupervisor.wait(for: speech, in: [.asr: .notDownloaded]) == .notDownloaded(.asr))
        #expect(HostSupervisor.wait(for: speech, in: [.asr: .downloading]) == .notDownloaded(.asr))
        #expect(HostSupervisor.wait(for: speech, in: [.asr: .failed("x")]) == .failed(.asr))
        #expect(HostSupervisor.wait(for: speech, in: [.asr: .running, .llm: .starting]) == nil)  // Transcribe goes ahead
        #expect(HostSupervisor.wait(for: both, in: [.asr: .running, .llm: .starting]) == .loading(.llm))
        // Models the app doesn't run (no runtime inside, or already running) are the host's to report.
        #expect(HostSupervisor.wait(for: both, in: [.asr: .external, .llm: .external]) == nil)
        #expect(HostSupervisor.wait(for: both, in: [:]) == nil)
    }

    @Test func onlyThisAppsPythonIsTakenForALeftover() {
        let prefix = "/Applications/OpenVoice.app/Contents/Resources/host/python/"
        #expect(HostSupervisor.isPython(prefix + "bin/python3.12", under: prefix))
        #expect(!HostSupervisor.isPython("/Users/me/OpenVoice/.venv/bin/python3", under: prefix))
        #expect(!HostSupervisor.isPython("/Volumes/OpenVoice/OpenVoice.app/Contents/Resources/host/python/bin/python3.12", under: prefix))
    }

    /// Homebrew's ffmpeg is found in an app opened from Finder (#359).
    @Test func theHostsPathHasHomebrewsFolders() {
        let finder = "/usr/bin:/bin:/usr/sbin:/sbin", both = "/opt/homebrew/bin:/usr/local/bin:"
        #expect(HostSupervisor.hostPath(finder) == both + finder)
        #expect(HostSupervisor.hostPath(nil) == both + finder)
        // A folder already there keeps its place.
        #expect(HostSupervisor.hostPath("/usr/bin:/usr/local/bin") == "/opt/homebrew/bin:/usr/bin:/usr/local/bin")
        #expect(HostSupervisor.hostPath(both + finder) == both + finder)
    }

    /// The Rust host runs only when chosen and bundled, and the Python host
    /// takes over when it keeps stopping (#318).
    @Test func theRustHostRunsOnlyWhenChosenAndBundled() {
        #expect(HostSupervisor.host(chosen: .python, rustBundled: true, fellBack: false) == .python)
        #expect(HostSupervisor.host(chosen: .rust, rustBundled: true, fellBack: false) == .rust)
        #expect(HostSupervisor.host(chosen: .rust, rustBundled: false, fellBack: false) == .python)
        #expect(HostSupervisor.host(chosen: .rust, rustBundled: true, fellBack: true) == .python)
    }

    /// A build with only the Rust host runs it whatever was chosen, and has
    /// no Python to fall back to.
    @Test func aBuildWithOnlyTheRustHostRunsIt() {
        for chosen in [HostImplementation.python, .rust] {
            for fellBack in [false, true] {
                #expect(HostSupervisor.host(chosen: chosen, rustBundled: true, pythonBundled: false,
                                            fellBack: fellBack) == .rust)
            }
        }
        #expect(HostSupervisor.host(chosen: .rust, rustBundled: false, pythonBundled: true, fellBack: false) == .python)
    }

    /// Picking Rust again after the fallback retries it; picking the same
    /// host otherwise changes nothing (#327).
    @Test func pickingAHostAfterOneFailedToStartStartsIt() {
        // The Rust host could not be launched: no process, so picking Python
        // must start it rather than wait for one to replace.
        #expect(HostSupervisor.startsPickedHost(state: .failed("not executable"), running: false))
        #expect(!HostSupervisor.startsPickedHost(state: .failed("not executable"), running: true))
        #expect(!HostSupervisor.startsPickedHost(state: .starting, running: false))
        #expect(!HostSupervisor.startsPickedHost(state: .external, running: false))
        #expect(!HostSupervisor.startsPickedHost(state: .running, running: true))
        #expect(!HostSupervisor.startsPickedHost(state: nil, running: false))
    }

    @Test func pickingRustAgainAfterTheFallbackRetriesIt() {
        #expect(HostSupervisor.appliesChoice(.rust, was: .rust, fellBack: true))
        #expect(!HostSupervisor.appliesChoice(.rust, was: .rust, fellBack: false))
        #expect(!HostSupervisor.appliesChoice(.python, was: .python, fellBack: true))
        #expect(HostSupervisor.appliesChoice(.python, was: .rust, fellBack: false))
        #expect(HostSupervisor.appliesChoice(.rust, was: .python, fellBack: false))
    }

    /// Rust is the default (#318); a user who picked Python keeps it.
    @Test func rustIsTheDefaultHost() throws {
        try withTestDefaults { defaults in
            #expect(HostImplementation.choice(in: defaults) == .rust)
            defaults.set("python", forKey: HostImplementation.defaultsKey)
            #expect(HostImplementation.choice(in: defaults) == .python)
            defaults.set("go", forKey: HostImplementation.defaultsKey)
            #expect(HostImplementation.choice(in: defaults) == .rust)
        }
    }

    /// Only this app's own Rust host counts as a leftover, never another copy's.
    @Test func onlyThisAppsRustHostIsTakenForALeftover() {
        let python = "/Applications/OpenVoice.app/Contents/Resources/host/python/"
        let rust = "/Applications/OpenVoice.app/Contents/Resources/rust-host/openvoice-host"
        #expect(HostSupervisor.isOurs(rust, python: python, rustHost: rust))
        #expect(HostSupervisor.isOurs(python + "bin/python3.12", python: python, rustHost: rust))
        #expect(!HostSupervisor.isOurs("/Volumes/OpenVoice/OpenVoice.app/Contents/Resources/rust-host/openvoice-host",
                                       python: python, rustHost: rust))
        #expect(!HostSupervisor.isOurs(rust + "-old", python: python, rustHost: rust))
        #expect(!HostSupervisor.isOurs(rust, python: python, rustHost: nil))
        // A build with only the Rust host has no Python of its own.
        #expect(HostSupervisor.isOurs(rust, python: nil, rustHost: rust))
        #expect(!HostSupervisor.isOurs(python + "bin/python3.12", python: nil, rustHost: rust))
    }

    @Test func pairSupportComesFromTheConnectedHost() {
        let fixed = Data(#"{"contract":"0.7","modes":["translate"]}"#.utf8)
        let paired = Data(#"{"contract":"0.7","modes":["translate"],"translation_pairs":[["fr","de"]]}"#.utf8)
        let empty = Data(#"{"contract":"0.7","modes":["translate"],"translation_pairs":[]}"#.utf8)
        #expect(HostSupervisor.hostProbe(fixed).pairs.isEmpty)
        let pairs = HostSupervisor.hostProbe(paired).pairs
        #expect(pairs["fr"] == ["de"])
        #expect(pairs["de"] == ["fr"])
        #expect(pairs["en"] == nil)
        #expect(HostSupervisor.hostProbe(empty).pairs.isEmpty)
        #expect(HostSupervisor.hostProbe(Data(#"{"translation_pairs":[["fr","de"]]}"#.utf8)) == .other)
    }

    @Test func onlyAnOpenVoiceHostsCapabilitiesPass() {
        func passes(_ json: String) -> Bool { HostSupervisor.hostProbe(Data(json.utf8)).isOurs }
        #expect(passes(#"{"contract": "0.7", "modes": ["polish", "raw"], "speeds": ["accurate"]}"#))
        #expect(!passes(#"{"status": "ok"}"#))
        #expect(!passes(#"{"contract": "", "modes": ["polish"]}"#))
        #expect(!passes(#"{"contract": 7, "modes": ["polish"]}"#))
        #expect(!passes(#"{"contract": "0.7"}"#))
        #expect(!passes(#"["contract", "modes"]"#))
        #expect(!passes("<html>OK</html>"))
        #expect(!passes(""))
    }

    @Test func aModelIsDownloadedOnlyWithAllItsWeights() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ov-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String = "x") throws { try Data(text.utf8).write(to: dir.appending(path: name)) }

        #expect(!HostSupervisor.isComplete(dir))
        try write("config.json")
        #expect(!HostSupervisor.isComplete(dir))
        try write("model.safetensors")
        #expect(HostSupervisor.isComplete(dir))

        try write("model.safetensors.index.json",
                  #"{"weight_map": {"a": "model-00001-of-00002.safetensors", "b": "model-00002-of-00002.safetensors"}}"#)
        try write("model-00001-of-00002.safetensors")
        #expect(!HostSupervisor.isComplete(dir))
        // A file still downloading: a link to a blob that isn't there yet.
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "model-00002-of-00002.safetensors"),
                                                   withDestinationURL: dir.appending(path: "blob.incomplete"))
        #expect(!HostSupervisor.isComplete(dir))
        try write("blob.incomplete")
        #expect(HostSupervisor.isComplete(dir))
    }

    @Test func aLogKeepsItsEnd() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "ov-log-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("0123456789".utf8).write(to: url)
        HostSupervisor.trim(url, to: 20)
        #expect(try String(contentsOf: url, encoding: .utf8) == "0123456789")
        HostSupervisor.trim(url, to: 4)
        #expect(try String(contentsOf: url, encoding: .utf8) == "6789")
    }

    @MainActor @Test func aReplacedHostCannotPublishItsLateProbe() async {
        let supervisor = HostSupervisor { _ in }
        let ready = await supervisor.probeReadiness(.host) { _ in
            await Task.yield()
            supervisor.approvalRemoved()
            let replacementReady = await supervisor.probeReadiness(.host) { _ in .ours(["fr": ["de"]]) }
            #expect(replacementReady)
            return .ours(["en": ["zh"]])
        }
        #expect(!ready)
        #expect(supervisor.state == .running)
        #expect(supervisor.translationPairs == ["fr": ["de"]])
    }

    /// Restarts wait for a typed question as they do for a session, and the end of one does not end the other.
    @MainActor @Test func aTypedQuestionHoldsBackRestarts() {
        let supervisor = HostSupervisor.shared
        #expect(!supervisor.inUse)
        supervisor.askStarted()
        #expect(supervisor.inUse && !supervisor.sessionRunning)
        supervisor.sessionStarted()
        supervisor.askEnded()
        #expect(supervisor.inUse)
        supervisor.askStarted()
        supervisor.sessionEnded()
        #expect(supervisor.inUse)
        supervisor.askEnded()
        #expect(!supervisor.inUse)
    }

    /// The host keeps the approvals it was given until it quits: with one taken back it starts again, once, and not
    /// under a typed question or a session.
    @MainActor @Test func aRemovedApprovalRestartsTheHostWhenNothingUsesIt() {
        var restarts: [HostSupervisor.Service] = []
        let supervisor = HostSupervisor { restarts.append($0) }
        supervisor.askStarted()
        supervisor.approvalRemoved()
        #expect(restarts.isEmpty && supervisor.restartPending)
        supervisor.sessionStarted()
        supervisor.askEnded()
        #expect(restarts.isEmpty && supervisor.restartPending)
        supervisor.sessionEnded()
        #expect(restarts == [.host] && !supervisor.restartPending)
        // Once is enough.
        supervisor.askStarted()
        supervisor.askEnded()
        supervisor.applyNotesAndTools()
        #expect(restarts == [.host])
        // With nothing running it restarts at once.
        supervisor.approvalRemoved()
        #expect(restarts == [.host, .host])
    }
}

/// The recorder completes Host replacement synchronously. The supervisor
/// decides whether and when to request it, and which launch inputs to use.
@MainActor
struct HostConfigurationTests {
    private let inputs = HostSupervisor.TestInputs()

    private func endpoint(_ model: String) {
        inputs.files.environment["OPENVOICE_ASR_MODEL"] = model
    }

    @Test func unchangedInputsAndLiveNotesAvoidRestarts() {
        inputs.files.environment["OPENVOICE_NOTES"] = "/fixture/notes.json"
        inputs.files.notes = Data(#"{"folders":["/first"]}"#.utf8)
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        host.applyEndpoints()
        host.applyHostImplementation()
        host.sessionStarted()
        inputs.files.notes = Data(#"{"folders":["/second"]}"#.utf8)
        host.applyNotesAndTools()
        #expect(!host.restartPending)
        host.sessionEnded()
        #expect(requests.isEmpty)
    }

    @Test func idleChangesApplyOnceAndLaterEditsWaitForRelease() {
        endpoint("A")
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        endpoint("B")
        host.applyEndpoints()
        #expect(requests == [.host])
        #expect(inputs.lastLaunch == inputs.files)
        #expect(!host.restartPending)
        host.applyEndpoints()
        #expect(requests == [.host])

        host.sessionStarted()
        endpoint("C")
        host.applyEndpoints()
        #expect(host.restartPending && requests == [.host])
        #expect(inputs.lastLaunch?.environment["OPENVOICE_ASR_MODEL"] == "B")
        host.sessionEnded()
        #expect(requests == [.host, .host])
        #expect(inputs.lastLaunch == inputs.files)
        #expect(!host.restartPending)
    }

    @Test(arguments: ["C", "A"])
    func deferredEndpointsUseOnlyTheFinalSelection(final: String) {
        endpoint("A")
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        host.sessionStarted()
        endpoint("B")
        host.applyEndpoints()
        #expect(host.restartPending && requests.isEmpty)
        endpoint(final)
        host.applyEndpoints()
        #expect(requests.isEmpty)
        host.sessionEnded()
        if final == "A" {
            #expect(requests.isEmpty)
            #expect(inputs.lastLaunch == nil)
        } else {
            #expect(requests == [.host])
            #expect(inputs.lastLaunch == inputs.files)
        }
        #expect(!host.restartPending)
        let completed = requests
        host.askStarted()
        host.askEnded()
        host.applyEndpoints()
        #expect(requests == completed)
    }

    @Test(arguments: [false, true])
    func serverReloadWaitsForBothConsumers(askEndsFirst: Bool) {
        inputs.files.environment["OPENVOICE_MCP"] = "/fixture/mcp.json"
        inputs.files.servers = Data(#"{"mcpServers":{}}"#.utf8)
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        host.sessionStarted()
        host.askStarted()
        inputs.files.servers = Data(#"{"mcpServers":{"one":{"command":"fixture"}}}"#.utf8)
        host.applyNotesAndTools()
        #expect(host.restartPending && requests.isEmpty)
        if askEndsFirst { host.askEnded() } else { host.sessionEnded() }
        #expect(host.inUse && host.restartPending && requests.isEmpty)
        if askEndsFirst { host.sessionEnded() } else { host.askEnded() }
        #expect(!host.inUse && !host.restartPending)
        #expect(requests == [.host])
        #expect(inputs.lastLaunch == inputs.files)
        host.applyNotesAndTools()
        #expect(requests == [.host])
    }

    @Test func revertingAnEndpointDoesNotUndoRevocation() {
        endpoint("A")
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        host.askStarted()
        endpoint("B")
        host.applyEndpoints()
        host.approvalRemoved()
        endpoint("A")
        host.applyEndpoints()
        #expect(requests.isEmpty && host.restartPending)
        host.askEnded()
        #expect(requests == [.host])
        #expect(inputs.lastLaunch == inputs.files)
        host.applyNotesAndTools()
        #expect(requests == [.host] && !host.restartPending)
    }

    @Test func aHostPickCanBeRevertedDuringAnAnswer() {
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        inputs.host = .python
        host.applyHostImplementation()
        #expect(requests == [.host] && host.runningHost == .python)
        host.askStarted()
        inputs.host = .rust
        host.applyHostImplementation()
        #expect(host.restartPending && requests == [.host])
        inputs.host = .python
        host.applyHostImplementation()
        host.askEnded()
        #expect(!host.restartPending && requests == [.host])
        #expect(host.runningHost == .python)
    }

    @Test func externalHostKeepsItsOwnSettings() {
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, external: true) { requests.append($0) }
        host.sessionStarted()
        endpoint("B")
        host.applyEndpoints()
        host.approvalRemoved()
        #expect(!host.restartPending)
        host.sessionEnded()
        inputs.host = .python
        host.applyHostImplementation()
        #expect(host.state == .external && host.runningHost == nil)
        #expect(requests.isEmpty && inputs.lastLaunch == nil)
    }

    private func drainSwitches(_ host: HostSupervisor) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while host.switchingSpeed {
            try #require(ContinuousClock.now < deadline, "Model switch did not finish: \(host.states)")
            await Task.yield()
        }
    }

    private func drainRestarts(_ requests: () -> [HostSupervisor.Service]) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while requests().isEmpty {
            try #require(ContinuousClock.now < deadline, "Deferred model restart did not run")
            await Task.yield()
        }
    }

    @Test(arguments: [false, true])
    func pendingModelChangesAndEndpointsDrainTogether(talkFirst: Bool) async throws {
        endpoint("A")
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, retiring: [.llm, .asr]) { requests.append($0) }
        host.askStarted()
        host.sessionStarted()
        inputs.talk = true
        if talkFirst { host.applyTalk() }
        host.applySpeed()
        if !talkFirst { host.applyTalk() }
        endpoint("B")
        host.applyEndpoints()
        #expect(!host.switchingSpeed && host.restartPending && requests.isEmpty)
        host.sessionEnded()
        endpoint("C")
        host.applyEndpoints()
        #expect(!host.switchingSpeed && host.restartPending && requests.isEmpty)
        host.askEnded()
        try await drainSwitches(host)
        #expect(host.carrying && !host.restartPending)
        #expect(requests.count == 3 && Set(requests) == [.asr, .llm, .host])
        #expect(inputs.lastLaunch == inputs.files)
        let completed = requests
        host.sessionStarted()
        host.sessionEnded()
        #expect(!host.switchingSpeed)
        try await drainSwitches(host)
        #expect(requests == completed)
    }

    // AgentChat checks the Host and only the text model before askStarted.
    // Keep this turn synchronous until admission so the queued switch cannot run first.
    @Test func queuedTalkSwitchProtectsAnAdmittedAnswer() async throws {
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, retiring: [.llm]) { requests.append($0) }
        try #require(host.hostIsUsable && host.wait(for: [.llm]) == nil)
        inputs.talk = true
        inputs.files.environment["OPENVOICE_LABS"] = "1"
        host.applyTalk()
        try #require(host.switchingSpeed && requests.isEmpty)
        try #require(host.hostIsUsable && host.wait(for: [.llm]) == nil)
        do {
            host.askStarted()
            defer { host.askEnded() }
            try await drainSwitches(host)
            #expect(!requests.contains(.llm), "Talk retired the text model during an admitted answer")
            #expect(!requests.contains(.host))
        }
        try await drainSwitches(host)
        #expect(requests.count == 2 && Set(requests) == [.llm, .host])
        #expect(inputs.lastLaunch == inputs.files && !host.restartPending)
    }

    @Test(arguments: [false, true])
    func queuedChangesWaitForTheLastConsumer(askEndsFirst: Bool) async throws {
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, retiring: [.llm, .asr]) { requests.append($0) }
        inputs.talk = true
        host.applyTalk()
        host.applySpeed()
        // A typed answer and a session using remote stages can both enter
        // before the queued work runs. Exercise admission unconditionally.
        try #require(host.hostIsUsable && host.wait(for: [.llm]) == nil && host.switchingSpeed)
        host.askStarted()
        host.sessionStarted()
        endpoint("B")
        host.applyEndpoints()
        try await drainSwitches(host)
        #expect(requests.isEmpty && !host.carrying && host.restartPending)
        if askEndsFirst { host.askEnded() } else { host.sessionEnded() }
        endpoint("C")
        host.applyEndpoints()
        #expect(host.inUse && !host.switchingSpeed && requests.isEmpty)
        if askEndsFirst { host.sessionEnded() } else { host.askEnded() }
        try await drainSwitches(host)
        #expect(requests.count == 3 && Set(requests) == [.llm, .asr, .host])
        #expect(inputs.lastLaunch == inputs.files && host.carrying && !host.restartPending)
        host.askStarted()
        host.askEnded()
        #expect(!host.switchingSpeed && requests.count == 3)
    }

    @Test(arguments: [false, true])
    func computerUseTextRestartWaitsForLastConsumer(askEndsFirst: Bool) async throws {
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, retiring: [.llm]) { requests.append($0) }
        host.askStarted()
        host.sessionStarted()
        inputs.computerUse = true
        host.applyNotesAndTools()
        #expect(host.restartPending && requests.isEmpty)

        if askEndsFirst { host.askEnded() } else { host.sessionEnded() }
        #expect(host.inUse && host.restartPending && requests.isEmpty)
        if askEndsFirst { host.sessionEnded() } else { host.askEnded() }

        try await drainRestarts { requests }
        #expect(requests == [.llm])
    }

    @Test func revertedTalkDoesNotLaunchObsoleteSettings() async throws {
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs) { requests.append($0) }
        inputs.talk = true
        inputs.files.environment["OPENVOICE_LABS"] = "1"
        host.applyTalk()
        try #require(host.hostIsUsable && host.wait(for: [.llm]) == nil)
        host.askStarted()
        try await drainSwitches(host)
        #expect(!host.carrying && requests.isEmpty)
        inputs.talk = false
        inputs.files.environment.removeValue(forKey: "OPENVOICE_LABS")
        host.applyTalk()
        host.askEnded()
        try await drainSwitches(host)
        #expect(!host.carrying && !host.restartPending)
        #expect(requests.isEmpty && inputs.lastLaunch == nil)
    }

    @Test func leavingTalkProtectsTheGapBeforeStandaloneTextStarts() async throws {
        inputs.talk = true
        inputs.files.environment["OPENVOICE_LABS"] = "1"
        weak var observed: HostSupervisor?
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, retiring: [.voice]) { service in
            requests.append(service)
            if service == .voice {
                // Routing already points to the standalone LLM, but its start
                // follows this retirement. A missing state alone permits entry.
                #expect(observed?.carrying == false)
                #expect(observed?.wait(for: [.llm]) == .loading(.llm))
            } else if service == .host {
                #expect(observed?.hostIsUsable == false)
            }
        }
        observed = host
        try #require(host.carrying && host.wait(for: [.llm]) == nil)
        inputs.talk = false
        inputs.files.environment.removeValue(forKey: "OPENVOICE_LABS")
        host.applyTalk()
        try await drainSwitches(host)
        #expect(requests == [.voice, .host])
        #expect(host.hostIsUsable && host.wait(for: [.llm]) == nil)
        #expect(inputs.lastLaunch == inputs.files && !host.restartPending)
    }

    @Test func editDuringRetirementUsesOnlyTheFinalTopology() async throws {
        endpoint("A")
        weak var observed: HostSupervisor?
        var requests: [HostSupervisor.Service] = []
        let host = HostSupervisor(inputs: inputs, retiring: [.llm]) { [inputs] service in
            requests.append(service)
            if service == .llm {
                inputs.talk = false
                inputs.files.environment["OPENVOICE_ASR_MODEL"] = "C"
                observed?.applyTalk()
                observed?.applyEndpoints()
            } else if service == .host {
                #expect(observed?.carrying == false, "Host restarted against the superseded Talk topology")
            }
        }
        observed = host
        inputs.talk = true
        endpoint("B")
        host.applyTalk()
        try await drainSwitches(host)
        #expect(requests == [.llm, .host])
        #expect(inputs.lastLaunch?.environment["OPENVOICE_ASR_MODEL"] == "C")
        #expect(!host.carrying && !host.restartPending && host.wait(for: [.llm]) == nil)
    }
}
