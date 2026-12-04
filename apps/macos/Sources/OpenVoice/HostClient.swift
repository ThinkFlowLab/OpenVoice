import Foundation

enum HostError: Error, LocalizedError {
    case invalidResponse
    case server(String)
    case unsupportedLanguage(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "host returned something that wasn't a valid HTTP response"
        case .server(let message):
            return message
        case .unsupportedLanguage(let language):
            return "the local host doesn't know the language \"\(language)\""
        }
    }
}

/// Talks to ../../host over plain HTTP — the local-model host pulled in
/// from PR3 (host/sessions/app.py), started with
/// host/workers/start_local.sh. Every model behind it runs on this Mac;
/// nothing leaves the device. Non-streaming /v1/dictate (transcribe/
/// translate), health, and speaker enrolment live here; the actual
/// hands-free dictation path (transcribe/translate/respond) goes through
/// HostListenSession's /v1/listen instead.
final class HostClient {
    struct TranscribeResult {
        let text: String
        let translatedText: String?
    }

    /// LanguagePreset's free-text names -> the host's ISO codes (see
    /// capabilities' `output_languages`). Falls back to treating the value
    /// as already being a code (e.g. a user who typed "zh" into the custom
    /// field), since Settings' language field predates this host and still
    /// stores free text by default. Shared with HostListenSession.
    private static let languageCodes: [String: String] = [
        "english": "en",
        "chinese": "zh",
        "chinese (simplified)": "zh-Hans",
        "chinese (traditional)": "zh-Hant",
        "cantonese": "yue",
        "japanese": "ja",
        "korean": "ko",
        "spanish": "es",
        "french": "fr",
        "german": "de",
        "italian": "it",
        "portuguese": "pt",
        "dutch": "nl",
        "russian": "ru",
        "polish": "pl",
        "czech": "cs",
        "ukrainian": "uk",
        "turkish": "tr",
        "arabic": "ar",
        "hebrew": "he",
        "persian": "fa",
        "hindi": "hi",
        "bengali": "bn",
        "marathi": "mr",
        "gujarati": "gu",
        "urdu": "ur",
        "tamil": "ta",
        "telugu": "te",
        "indonesian": "id",
        "malay": "ms",
        "vietnamese": "vi",
        "thai": "th",
        "burmese": "my",
        "khmer": "km",
        "tagalog": "tl",
    ]

    static func outputLanguageCode(for displayName: String) -> String {
        languageCodes[displayName.lowercased()] ?? displayName
    }

    private var baseURL: URL {
        URL(string: AppSettings.shared.hostBaseURL) ?? URL(string: "http://127.0.0.1:8765")!
    }

    struct HealthInfo: Decodable {
        struct Backend: Decodable { let ok: Bool; let model: String? }
        let status: String
        let backends: [String: Backend]
    }

    /// Used by the Settings window to show whether the host and its model
    /// servers (ASR/LLM, started separately via host/workers/start_local.sh)
    /// are actually reachable.
    func fetchHealth() async throws -> HealthInfo {
        let url = baseURL.appendingPathComponent("v1/health")
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw HostError.invalidResponse
        }
        return try JSONDecoder().decode(HealthInfo.self, from: data)
    }

    func transcribe(audioFileURL: URL, targetLanguage: String?) async throws -> TranscribeResult {
        let url = baseURL.appendingPathComponent("v1/dictate")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        let boundary = "OpenVoice-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = try multipartBody(audioFileURL: audioFileURL, boundary: boundary, targetLanguage: targetLanguage)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw HostError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw HostError.server(message)
        }

        // /v1/dictate always returns `text`; in translate mode that's the
        // translation and `raw` is the original transcript, in transcribe
        // mode `text` is the transcript itself. Either way `text` is what
        // gets pasted, so that's all this needs.
        struct DictateResponse: Decodable { let text: String; let raw: String? }
        let decoded = try JSONDecoder().decode(DictateResponse.self, from: data)
        let isTranslate = targetLanguage != nil
        return TranscribeResult(
            text: isTranslate ? (decoded.raw ?? decoded.text) : decoded.text,
            translatedText: isTranslate ? decoded.text : nil
        )
    }

    private func multipartBody(audioFileURL: URL, boundary: String, targetLanguage: String?) throws -> Data {
        let audioData = try Data(contentsOf: audioFileURL)
        var body = Data()

        func append(_ string: String) {
            body.append(string.data(using: .utf8)!)
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"audio\"; filename=\"segment.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(audioData)
        append("\r\n")

        var options: [String: Any] = ["language": "auto", "speed": AppSettings.shared.speedPreference]
        if let targetLanguage, !targetLanguage.isEmpty {
            options["mode"] = "translate"
            options["output_language"] = Self.outputLanguageCode(for: targetLanguage)
        } else {
            options["mode"] = "transcribe"
        }
        if let dictionary = VocabularyStore.shared.dictionaryPayload {
            options["dictionary"] = dictionary
        }
        let optionsJSON = try JSONSerialization.data(withJSONObject: options)
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"options\"\r\n\r\n")
        body.append(optionsJSON)
        append("\r\n")

        append("--\(boundary)--\r\n")
        return body
    }

    // MARK: - Speaker enrolment (host/sessions/speakers.py)

    struct EnrolledSpeaker: Decodable, Identifiable {
        let id: String
        let name: String
    }

    /// `audioFileURL` needs ~10s of the person's own speech, recorded with
    /// their consent (consent=true is the only thing that flag means here —
    /// there's no separate UI confirmation step on the host side).
    func enrollSpeaker(name: String, audioFileURL: URL) async throws {
        let url = baseURL.appendingPathComponent("v1/speakers")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let boundary = "OpenVoice-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let audioData = try Data(contentsOf: audioFileURL)
        var body = Data()
        func append(_ string: String) { body.append(string.data(using: .utf8)!) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"audio\"; filename=\"enroll.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(audioData)
        append("\r\n")
        for (field, value) in [("name", name), ("consent", "true")] {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(field)\"\r\n\r\n")
            append(value)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { throw HostError.invalidResponse }
        guard httpResponse.statusCode == 200 else {
            throw HostError.server(String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)")
        }
    }

    func listEnrolledSpeakers() async throws -> [EnrolledSpeaker] {
        let url = baseURL.appendingPathComponent("v1/speakers")
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw HostError.invalidResponse
        }
        struct SpeakersResponse: Decodable { let speakers: [EnrolledSpeaker] }
        return try JSONDecoder().decode(SpeakersResponse.self, from: data).speakers
    }

    func deleteEnrolledSpeaker(id: String) async throws {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        let url = baseURL.appendingPathComponent("v1/speakers").appendingPathComponent(encoded)
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { throw HostError.invalidResponse }
        guard httpResponse.statusCode == 200 else {
            throw HostError.server(String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)")
        }
    }
}
