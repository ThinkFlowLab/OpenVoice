import Foundation
import Testing
@testable import OpenVoice

struct HostStatusTests {
    private func health(_ json: String) throws -> HostStatus.Health {
        try JSONDecoder().decode(HostStatus.Health.self, from: Data(json.utf8))
    }

    /// A fast model that is configured but stopped is listed with ok: false
    /// (as /v1/health reports it); sending `fast` then fails every sentence.
    @Test func fastOnlyWhileItAnswers() throws {
        let down = try health(#"{"status":"ok","backends":{"asr":{"ok":true,"model":"Qwen/Qwen3-ASR-1.7B"},"asr_fast":{"ok":false,"model":"Qwen3-ASR-1.7B-4bit"}}}"#)
        let up = try health(#"{"status":"ok","backends":{"asr":{"ok":true,"model":"a"},"asr_fast":{"ok":true,"model":"b"}}}"#)
        let none = try health(#"{"status":"ok","backends":{"asr":{"ok":true,"model":"a"}}}"#)
        #expect(!HostStatus.fastAnswers(down))
        #expect(HostStatus.fastAnswers(up))
        #expect(!HostStatus.fastAnswers(none))
        #expect(!HostStatus.fastAnswers(nil))
    }
}
