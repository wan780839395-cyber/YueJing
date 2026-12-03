import CryptoKit
import Foundation

public struct StoryVectorMemoryConfig: Sendable {
    public enum Remote: Sendable {
        /// Derive the sibling /embeddings of the currently approved chat configuration.
        case currentEndpoint(model: String)
        /// An explicit HTTPS destination uses only its own request-local credential.
        case custom(endpoint: URL, model: String, apiKey: String = "")
    }
    public var enabled: Bool
    public var topK: Int
    public var remote: Remote?
    public init(enabled: Bool = false, topK: Int = 3, remote: Remote? = nil) {
        self.enabled = enabled; self.topK = topK; self.remote = remote
    }
}

public protocol StoryEmbeddingProvider: Sendable {
    /// Stable identity of the vector space, including model and revision. Never a credential.
    var spaceID: String { get }
    func embeddings(for texts: [String]) async throws -> [[Double]]
}

/// Stable hashed character frequencies work on unsegmented Chinese and survive process restarts.
struct LocalStoryEmbedding: StoryEmbeddingProvider {
    let spaceID = "character-frequency-512-v1"
    func embeddings(for texts: [String]) async throws -> [[Double]] {
        texts.map { text in
            var bins = Array(repeating: 0.0, count: 512)
            for scalar in text.lowercased().unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
                let hash = scalar.value &* 2654435761
                bins[Int(hash >> 23)] += 1
            }
            return bins
        }
    }
}

enum StoryEmbeddingError: LocalizedError {
    case invalidResponse, requestFailed
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "向量结果无效或维度不一致，无法检索。"
        case .requestFailed: return "向量请求失败，请检查嵌入端点、模型和授权。"
        }
    }
}

struct RemoteStoryEmbedding: StoryEmbeddingProvider {
    let target: URL, model: String
    private let chat: StoryModelConfiguration
    private let customKey: String?
    var spaceID: String {
        "remote:" + Data(SHA256.hash(data: Data((target.absoluteString + "\n" + model).utf8))).base64EncodedString()
    }

    init(_ remote: StoryVectorMemoryConfig.Remote, chat: StoryModelConfiguration) throws {
        self.chat = chat
        switch remote {
        case .currentEndpoint(let model):
            let suffix = "/chat/completions"
            var path = chat.endpoint.absoluteString
            if path.hasSuffix("/") { path.removeLast() }
            guard path.hasSuffix(suffix), let url = URL(string: String(path.dropLast(suffix.count)) + "/embeddings")
            else { throw StoryModelVaultError.invalidEndpoint }
            target = url; self.model = model; customKey = nil
        case .custom(let url, let model, let key):
            guard url.baseURL == nil else { throw StoryModelVaultError.invalidEndpoint }
            if !key.isEmpty { try StoryModelVault.validateKey(key) }
            target = url; self.model = model; customKey = key
        }
        // A chat-specific cleartext approval never authorizes uploading text to another path.
        guard target.scheme?.lowercased() == "https", target.path.hasSuffix("/embeddings")
        else { throw StoryModelVaultError.invalidEndpoint }
        let checked = try StoryModelVault.configuration(endpoint: target.absoluteString, model: model)
        guard checked.endpoint.absoluteString == target.absoluteString else { throw StoryModelVaultError.invalidEndpoint }
    }

    func request(for texts: [String], record: StoryModelVault.Record?) throws -> URLRequest {
        // This happens before the chat preview. Recheck live direct-send consent on every batch.
        let chatKey = try StoryModelVault.credential(for: chat, record: record, requireDirectApproval: true)
        var request = StoryModelSessionPolicy.request(to: target, key: customKey ?? chatKey)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "input": texts])
        return request
    }

    func embeddings(for texts: [String]) async throws -> [[Double]] {
        try Task.checkCancellation()
        let request = try self.request(for: texts, record: StoryModelVault.read())
        let settings = StoryModelSessionPolicy.settings(for: target)
        settings.timeoutIntervalForResource = 30
        let session = URLSession(configuration: settings, delegate: StoryModelSessionPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        struct Item: Decodable { let index: Int; let embedding: [Double] }
        struct Reply: Decodable { let data: [Item] }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            let task = bytes.task
            return try await withTaskCancellationHandler {
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw StoryEmbeddingError.requestFailed }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < StoryBuffer.maxBytes else { throw StoryEmbeddingError.invalidResponse }
                    data.append(byte)
                }
                let items = try JSONDecoder().decode(Reply.self, from: data).data.sorted { $0.index < $1.index }
                guard items.map(\.index) == Array(texts.indices) else { throw StoryEmbeddingError.invalidResponse }
                return items.map(\.embedding)
            } onCancel: { task.cancel() }
        } catch {
            try Task.checkCancellation()
            throw (error as? StoryEmbeddingError) ?? .requestFailed
        }
    }
}

struct StoryVectorRow: Sendable {
    let sequence: Int, snippet: String, vector: [Double]
}

enum StoryVectorMemory {
    /// Scale before squaring to keep finite, nonzero embeddings comparable regardless of magnitude.
    static func unit(_ vector: [Double]) -> [Double]? {
        guard (1...8192).contains(vector.count), vector.allSatisfy(\.isFinite),
              let scale = vector.map({ abs($0) }).max(), scale > 0 else { return nil }
        let scaled = vector.map { $0 / scale }
        let norm = sqrt(scaled.reduce(0) { $0 + $1 * $1 })
        return scaled.map { $0 / norm }
    }

    static func references(sessionID: UUID, turns: [StoryTurn], action: String, topK: Int,
                           store: LibraryStore, provider: any StoryEmbeddingProvider,
                           regex: StoryRegexPipeline) async throws -> [String] {
        let summaries = try await store.savedStorySummaries(sessionID: sessionID)
        let latest = Dictionary(summaries.map { ($0.turnID, $0.text) }, uniquingKeysWith: { _, new in new })
        let cached = try await store.storyVectorRows(sessionID: sessionID, space: provider.spaceID)
        var rows: [StoryVectorRow] = [], missing: [(Int, String)] = []
        for turn in turns {
            let text = regex.apply(.promptHistory, to: latest[turn.id] ?? turn.narration, placement: .narration)
            let snippet = String(text.prefix(240)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !snippet.isEmpty, snippet.utf8.count <= 4096 else { continue }
            if let hit = cached[turn.sequence], hit.snippet == snippet { rows.append(hit) }
            else { missing.append((turn.sequence, snippet)) }
        }
        guard !rows.isEmpty || !missing.isEmpty else { return [] }
        // Batch cache misses with the query. Only the derived index, never the action, is persisted.
        let texts = [action] + missing.map { $0.1 }
        var vectors: [[Double]] = []
        for start in stride(from: 0, to: texts.count, by: 8) {
            try Task.checkCancellation()
            let batch = Array(texts[start..<min(start + 8, texts.count)])
            let result = try await provider.embeddings(for: batch)
            guard result.count == batch.count, result.allSatisfy({ (1...8192).contains($0.count) && $0.allSatisfy(\.isFinite) })
            else { throw StoryEmbeddingError.invalidResponse }
            vectors += result
        }
        try Task.checkCancellation()
        let newRows = zip(missing, vectors.dropFirst()).map { item, vector in
            StoryVectorRow(sequence: item.0, snippet: item.1, vector: vector)
        }
        rows += newRows
        guard rows.allSatisfy({ $0.vector.count == vectors[0].count }) else { throw StoryEmbeddingError.invalidResponse }
        if !newRows.isEmpty { try await store.saveStoryVectors(newRows, sessionID: sessionID, space: provider.spaceID) }
        guard let query = unit(vectors[0]) else { return [] }
        let ranked = rows.compactMap { row -> (StoryVectorRow, Double)? in
            guard let candidate = unit(row.vector) else { return nil }
            return (row, zip(query, candidate).reduce(0) { $0 + $1.0 * $1.1 })
        }.sorted { $0.1 == $1.1 ? $0.0.sequence > $1.0.sequence : $0.1 > $1.1 }
        return ranked.prefix(topK).map { "第\($0.0.sequence)幕：\($0.0.snippet)" }
    }
}
