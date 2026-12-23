import Foundation

/// Lists the models advertised by an OpenAI-compatible server using only draft credentials.
enum CloudModels {
    enum Failure: Error, Equatable {
        case invalidURL, invalidKey, authentication, unsupported, rateLimited, network
        case invalidResponse, emptyList, redirected, server(Int), cancelled
    }

    private static let maximumResponseBytes = 4 * 1024 * 1024

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    static let modelsPath = "/v1/models"
    static let speechModelsPath = "/v1/audio/transcriptions/models"

    static func discover(url: String, key: String, stage: Stage = .llm,
                         session: URLSession = CloudModels.session) async throws(Failure) -> [String] {
        guard let base = StageEndpoints.baseURL(url, hasKey: !key.isEmpty) else { throw .invalidURL }
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw .invalidKey }
        do throws(Failure) {
            return try await list(base, path: modelsPath, key: key, session: session)
        } catch {
            guard stage == .asr, error == .unsupported || error == .emptyList else { throw error }
            let firstFailure = error
            do throws(Failure) {
                return try await list(base, path: speechModelsPath, key: key, session: session)
            } catch {
                throw error == .unsupported ? firstFailure : error
            }
        }
    }

    private static func list(_ base: URL, path: String, key: String,
                             session: URLSession) async throws(Failure) -> [String] {
        guard !Task.isCancelled else { throw .cancelled }
        var request = URLRequest(url: base.appending(path: String(path.dropFirst())), timeoutInterval: 8)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        var data = Data()
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: RejectRedirects())
            let task = bytes.task
            defer { task.cancel() }
            guard !Task.isCancelled else { throw Failure.cancelled }
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            switch http.statusCode {
            case 200...299: break
            case 300...399: throw Failure.redirected
            case 401, 403: throw Failure.authentication
            case 404, 405, 501: throw Failure.unsupported
            case 429: throw Failure.rateLimited
            default: throw Failure.server(http.statusCode)
            }
            try await withTaskCancellationHandler {
                for try await byte in bytes {
                    guard data.count < maximumResponseBytes else { throw Failure.invalidResponse }
                    data.append(byte)
                }
            } onCancel: {
                task.cancel()
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw .cancelled
            }
            throw .network
        }
        guard !Task.isCancelled else { throw .cancelled }
        guard let ids = try? decodeIDs(data) else { throw .invalidResponse }
        // Model IDs are opaque; Swift String equality folds canonically equivalent spellings.
        var seen: Set<Data> = []
        let models = ids.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert(Data($0.utf8)).inserted
        }
        guard !models.isEmpty else { throw .emptyList }
        return models
    }

    static func decodeIDs(_ data: Data) throws -> [String] {
        struct List: Decodable {
            struct Entry: Decodable { let id: String }
            let data: [Entry]
        }
        return try JSONDecoder().decode(List.self, from: data).data.map(\.id)
    }

    final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}
