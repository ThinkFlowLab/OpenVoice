import Foundation

/// OpenAI-compatible servers that other apps run on this Mac, and their
/// models, for the Model tab's text and translation choices. On this Mac,
/// so choosing one needs no consent.
enum LocalServers {
    struct Model: Hashable {
        let url: String
        let id: String
    }

    static let known = [("Ollama", "http://127.0.0.1:11434"), ("LM Studio", "http://127.0.0.1:1234")]

    /// The app behind a server URL, if it is one of `known`.
    static func name(of url: String) -> String? {
        known.first { $0.1 == url }?.0
    }

    /// The models each known server lists now; a server that isn't running lists none.
    static func models() async -> [Model] {
        var found: [Model] = []
        for (_, url) in known {
            var request = URLRequest(url: URL(string: url + "/v1/models")!)
            request.timeoutInterval = 1
            guard let (data, _) = try? await URLSession.shared.data(for: request) else { continue }
            found += ids(data).map { Model(url: url, id: $0) }
        }
        return found
    }

    /// The model ids in an OpenAI-style `/v1/models` answer.
    static func ids(_ data: Data) -> [String] {
        struct List: Decodable {
            struct Entry: Decodable { let id: String }
            let data: [Entry]
        }
        return (try? JSONDecoder().decode(List.self, from: data))?.data.map(\.id) ?? []
    }
}
