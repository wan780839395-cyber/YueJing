import CryptoKit
import Foundation

public struct StoryVectorMemoryConfig: Sendable {
    public enum Remote: Sendable {
        /// Derive the sibling /embeddings of the currently approved chat configuration.
        case currentEndpoint(model: String)
        /// An explicit HTTPS destination uses only its own request-local credential.
        case custom(endpoint: URL, model: String, apiKey: String = "")
        /// App selection. Contains only the reviewed destination and a revocable authorization ID.
        case approved(StoryEmbeddingApproval)
    }
    public var enabled: Bool
    public var topK: Int
    public var remote: Remote?
    public var localWindow: Int
    public init(enabled: Bool = false, topK: Int = 3, remote: Remote? = nil, localWindow: Int = 240) {
        self.localWindow = localWindow
        self.enabled = enabled; self.topK = topK; self.remote = remote
    }

    public var retrievalSummary: String {
        guard enabled, topK > 0 else { return "向量记忆已关闭" }
        guard let remote else { return "本机整幕检索 · 每段最多 \(localWindow) 字 · Top-\(topK)" }
        switch remote {
        case .approved(let choice):
            let kind = choice.profile == nil ? "同源嵌入" : "独立嵌入"
            return "\(kind) · \(choice.model) · \(StoryModelVault.displayEndpoint(choice.endpoint)) · Top-\(topK)"
        case .currentEndpoint(let model):
            return "同源嵌入 · \(model) · Top-\(topK)"
        case .custom(let endpoint, let model, _):
            return "独立嵌入 · \(model) · \(StoryModelVault.displayEndpoint(endpoint.absoluteString)) · Top-\(topK)"
        }
    }
}

public protocol StoryEmbeddingProvider: Sendable {
    /// Stable identity of the vector space, including model and revision. Never a credential.
    var spaceID: String { get }
    func embeddings(for texts: [String]) async throws -> [[Double]]
}

/// Remote history is deliberately narrower than on-device retrieval.
protocol StoryRemoteEmbeddingProvider: StoryEmbeddingProvider {}

/// Stable hashed character unigrams + adjacent bigrams work on unsegmented Chinese
/// (preserving proper nouns and compound locations) and survive process restarts.
struct LocalStoryEmbedding: StoryEmbeddingProvider {
    let spaceID = "character-ngram-512-v2"
    // The existing table has one slot per branch/turn. A preview must not evict a reviewed
    // remote index and cause a fresh upload of the entire chat on the next direct send.
    var preserveRemoteIndex = StoryEmbeddingModelVault.hasSelection()
    func embeddings(for texts: [String]) async throws -> [[Double]] {
        texts.map { text in
            var bins = Array(repeating: 0.0, count: 512)
            var previous: UInt32?
            for scalar in text.lowercased().unicodeScalars {
                guard CharacterSet.alphanumerics.contains(scalar) else {
                    previous = nil
                    continue
                }
                let value = scalar.value
                let unigram = value &* 2654435761
                bins[Int(unigram >> 23)] += 0.5
                if let prev = previous {
                    let bigram = ((prev &* 16777619) ^ value) &* 2246822519
                    bins[Int(bigram >> 23)] += 2.0
                }
                previous = value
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

struct RemoteStoryEmbedding: StoryRemoteEmbeddingProvider {
    let target: URL, model: String
    private let chat: StoryModelConfiguration
    private let customKey: String?
    private let approval: StoryEmbeddingApproval?
    var spaceID: String {
        let revision = approval?.profile?.revision ?? chat.embeddingBindingID
        let space = [target.absoluteString, model, revision?.uuidString ?? ""].joined(separator: "\n")
        return "remote-prose-v2:" + Data(SHA256.hash(data: Data(space.utf8))).base64EncodedString()
    }

    init(_ remote: StoryVectorMemoryConfig.Remote, chat: StoryModelConfiguration) throws {
        self.chat = chat
        switch remote {
        case .currentEndpoint(let model):
            guard let url = URL(string: try StoryEmbeddingApproval.sibling(of: chat))
            else { throw StoryModelVaultError.invalidEndpoint }
            target = url; self.model = model; customKey = nil; approval = nil
        case .custom(let url, let model, let key):
            guard url.baseURL == nil else { throw StoryModelVaultError.invalidEndpoint }
            if !key.isEmpty { try StoryModelVault.validateKey(key) }
            target = url; self.model = model; customKey = key; approval = nil
        case .approved(let frozen):
            target = try frozen.validatedTarget(for: chat)
            model = frozen.model; customKey = nil; approval = frozen
        }
        // A chat-specific cleartext approval never authorizes uploading text to another path.
        guard target.scheme?.lowercased() == "https", target.path.hasSuffix("/embeddings")
        else { throw StoryModelVaultError.invalidEndpoint }
        let checked = try StoryModelVault.configuration(endpoint: target.absoluteString, model: model)
        guard checked.endpoint.absoluteString == target.absoluteString else { throw StoryModelVaultError.invalidEndpoint }
    }

    func request(for texts: [String], record: StoryModelVault.Record?,
                 store: StoryEmbeddingModelVault.Store = .live) throws -> URLRequest {
        try Task.checkCancellation()
        let body = try JSONSerialization.data(withJSONObject: ["model": model, "input": texts])
        // Each batch uses the exact live record and consent, even after a cached or delayed preview.
        let key: String
        if let approval { key = try store.credential(for: approval, chat: chat) }
        else {
            let chatKey = try StoryModelVault.credential(for: chat, record: record, requireDirectApproval: true)
            key = customKey ?? chatKey
        }
        var request = StoryModelSessionPolicy.request(to: target, key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func decode(_ data: Data, count: Int) throws -> [[Double]] {
        struct Item: Decodable { let index: Int; let embedding: [Double] }
        struct Reply: Decodable { let data: [Item] }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw StoryEmbeddingError.invalidResponse }
        let items = reply.data.sorted { $0.index < $1.index }
        guard items.count == count, let width = items.first?.embedding.count, width > 0,
              items.enumerated().allSatisfy({ $0.offset == $0.element.index && $0.element.embedding.count == width })
        else { throw StoryEmbeddingError.invalidResponse }
        return items.map(\.embedding)
    }

    func embeddings(for texts: [String]) async throws -> [[Double]] {
        try Task.checkCancellation()
        #if DEBUG && targetEnvironment(simulator)
        if StoryOfflineTurnFixture.requested { throw URLError(.notConnectedToInternet) }
        #endif
        let record: StoryModelVault.Record?
        if approval == nil { record = try StoryModelVault.readRecord(matching: chat) }
        else { record = nil }
        let request = try self.request(for: texts, record: record)
        let settings = StoryModelSessionPolicy.settings(for: target)
        settings.timeoutIntervalForResource = 30
        let session = URLSession(configuration: settings, delegate: StoryModelSessionPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            let task = bytes.task
            return try await withTaskCancellationHandler {
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw StoryEmbeddingError.requestFailed }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < StoryBuffer.maxBytes else { throw StoryEmbeddingError.invalidResponse }
                    data.append(byte)
                }
                try Task.checkCancellation()
                let result = try Self.decode(data, count: texts.count)
                if let approval { _ = try StoryEmbeddingModelVault.Store.live.credential(for: approval, chat: chat) }
                return result
            } onCancel: { task.cancel() }
        } catch {
            try Task.checkCancellation()
            if error is StoryEmbeddingConsentError || error is StoryModelVaultError { throw error }
            throw (error as? StoryEmbeddingError) ?? .requestFailed
        }
    }
}

struct StoryVectorRow: Sendable {
    let sequence: Int, snippet: String, vector: [Double]
}

enum StoryVectorMemory {
    /// Historical input to a separate provider is derived from the active, non-hidden reply
    /// alone. Do not run prompt replacements here, as those can expand private variables.
    static func remoteProse(_ turn: StoryTurn) -> String {
        guard !turn.isHearingProjection, turn.canContinueReply, let raw = turn.assistantText else { return "" }
        return StoryFrontendBlockParser.narrativeProse(in: raw)
    }

    /// Scale before squaring to keep finite, nonzero embeddings comparable regardless of magnitude.
    static func unit(_ vector: [Double]) -> [Double]? {
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite),
              let scale = vector.map({ abs($0) }).max(), scale > 0 else { return nil }
        let scaled = vector.map { $0 / scale }
        let norm = sqrt(scaled.reduce(0) { $0 + $1 * $1 })
        return scaled.map { $0 / norm }
    }

    static func references(sessionID: UUID, turns: [StoryTurn], action: String, topK: Int,
                           store: LibraryStore, provider: any StoryEmbeddingProvider,
                           regex: StoryRegexPipeline) async throws -> [String] {
        try await recall(sessionID: sessionID, turns: turns, action: action, topK: topK,
                         store: store, provider: provider, regex: regex).map(\.formatted)
    }

    static func recall(sessionID: UUID, turns: [StoryTurn], action: String, topK: Int,
                       store: LibraryStore, provider: any StoryEmbeddingProvider,
                       regex: StoryRegexPipeline, localWindow: Int = 240,
                       revision: Int? = nil) async throws -> [StoryHistoryReference] {
        guard topK > 0 else { return [] }
        let remote = provider is any StoryRemoteEmbeddingProvider
        let local = provider as? LocalStoryEmbedding
        let queryText = local == nil ? action : StoryDataBankText.query(action: action, turns: turns)
        let search = StoryHistoryPassageSearch(query: queryText, size: localWindow)
        let depths = StoryRegexPipeline.visibleMessageDepths(in: turns, includingInput: !action.isEmpty)
        var latest: [UUID: String] = [:]
        if !remote {
            let summaries = try await store.savedStorySummaries(sessionID: sessionID)
            let safe = Set(turns.prefix { !$0.isHearingProjection }.map(\.id))
            for summary in summaries where safe.contains(summary.turnID) { latest[summary.turnID] = summary.text }
        }
        let cached = try await store.storyVectorRows(sessionID: sessionID, space: provider.spaceID)
        var rows: [StoryVectorRow] = [], missing: [(Int, String)] = []
        var candidates: [Int: StoryHistoryReference] = [:]
        var lexical: [Int: Double] = [:]
        for (offset, turn) in turns.enumerated() where !turn.isSystem && turn.messageKind != .ooc {
            try Task.checkCancellation()
            let regex = regex.forHistory(turn)
            let reference: StoryHistoryReference
            if local != nil {
                var pieces: [(StoryHistoryReference.Origin, String)] = []
                if let summary = latest[turn.id] {
                    pieces.append((.summary, StoryFrontendBlockParser.narrativeProse(in: summary)))
                }
                let depth = turns.count - offset - 1
                if let reply = turn.assistantText {
                    let text = regex.apply(.promptHistory, to: reply, placement: .narration, depth: depth,
                                           visibleMessageDepth: depths[turn.sequence].narration)
                    pieces.append((.narration, StoryFrontendBlockParser.narrativeProse(in: text)))
                }
                if let user = turn.userText {
                    let text = regex.apply(.promptHistory, to: user, placement: .action, depth: depth,
                                           visibleMessageDepth: depths[turn.sequence].action)
                    pieces.append((.player, StoryFrontendBlockParser.narrativeProse(in: text)))
                }
                guard let (selected, score) = try search.best(sequence: turn.sequence, sources: pieces) else { continue }
                reference = selected
                lexical[turn.sequence] = score
            } else {
                // Do not expand the reviewed upload boundary when the user
                // changes the size of an on-device retrieval passage.
                let text = remote ? remoteProse(turn)
                    : regex.apply(.promptHistory, to: latest[turn.id] ?? turn.narration, placement: .narration)
                let snippet = String(text.prefix(240)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !snippet.isEmpty else { continue }
                reference = .init(sequence: turn.sequence, origin: !remote && latest[turn.id] != nil ? .summary : .narration,
                                  excerpt: snippet)
            }
            candidates[turn.sequence] = reference
            if let hit = cached[turn.sequence], hit.snippet.utf8.elementsEqual(reference.excerpt.utf8) {
                rows.append(hit)
            } else {
                missing.append((turn.sequence, reference.excerpt))
            }
        }
        guard !rows.isEmpty || !missing.isEmpty else { return [] }
        // Batch cache misses with the query. Only the derived index, never the action, is persisted.
        let texts = [queryText] + missing.map { $0.1 }
        var vectors: [[Double]] = []
        for start in stride(from: 0, to: texts.count, by: 8) {
            try Task.checkCancellation()
            if remote, let revision { try await store.checkStoryVectorSource(sessionID: sessionID, revision: revision) }
            let batch = Array(texts[start..<min(start + 8, texts.count)])
            let result = try await provider.embeddings(for: batch)
            guard result.count == batch.count, result.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isFinite) })
            else { throw StoryEmbeddingError.invalidResponse }
            vectors += result
        }
        try Task.checkCancellation()
        let newRows = zip(missing, vectors.dropFirst()).map { item, vector in
            StoryVectorRow(sequence: item.0, snippet: item.1, vector: vector)
        }
        rows += newRows
        guard rows.allSatisfy({ $0.vector.count == vectors[0].count }) else { throw StoryEmbeddingError.invalidResponse }
        if !newRows.isEmpty, local?.preserveRemoteIndex != true {
            try await store.saveStoryVectors(newRows, sessionID: sessionID, space: provider.spaceID, revision: revision)
        }
        guard let query = unit(vectors[0]) else { return [] }
        let ranked = rows.compactMap { row -> (StoryVectorRow, Double)? in
            guard let candidate = unit(row.vector) else { return nil }
            let score = zip(query, candidate).reduce(0.0) { $0 + $1.0 * $1.1 }
            if local != nil && score <= 0 && (lexical[row.sequence] ?? 0) <= 0 { return nil }
            return (row, score + (lexical[row.sequence] ?? 0))
        }.sorted { $0.1 == $1.1 ? $0.0.sequence > $1.0.sequence : $0.1 > $1.1 }
        return ranked.prefix(topK).compactMap { candidates[$0.0.sequence] }
    }
}
