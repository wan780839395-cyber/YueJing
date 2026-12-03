import Foundation

/// The model may suggest facts, never their branch or owning turn. An omitted id means insert;
/// an update must refer to a record actually offered in this analysis request.
struct StoryBranchAnalysis: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: String?, content: String, keywords: [String]?
    }
    let summary: String?
    let entries: [Entry]?

    static func run(turn: StoryTurn, interval: Int, sessionID: UUID, store: LibraryStore,
                    customPromptTemplate: String?, configuration: StoryModelConfiguration, completion: StoryCompletion) async throws -> StorySummaryDraft? {
        let turns = try await store.storyTurns(sessionID: sessionID)
            .filter { $0.sequence <= turn.sequence }.suffix(interval)
        guard turns.last?.id == turn.id else { throw StoryTurnError.staleCount }
        let local = try await store.storyWorldBookEntries(sessionID: sessionID).filter { $0.sessionID == sessionID.uuidString }
        let prior = try await store.savedStorySummaries(sessionID: sessionID).last?.text ?? ""
        let context: [String: Any] = ["priorSummary": prior, "turns": turns.map { ["action": $0.action, "narration": $0.narration] },
                                      "entries": local.map { ["id": $0.id, "content": $0.content, "keywords": $0.keywords] as [String: Any] }]
        let instruction = customPromptTemplate ?? "根据上次摘要和本段已提交的行动、正文，整理本分支剧情。仅返回 JSON：{\"summary\":\"剧情摘要\",\"entries\":[{\"content\":\"世界书事实\",\"keywords\":[\"触发词\"]}]}。更新已有条目时附其 id；新增时省略 id。不要编造事实。"
        let input = try JSONSerialization.data(withJSONObject: context)
        let messages = [["role": "system", "content": instruction], ["role": "user", "content": String(decoding: input, as: UTF8.self)]]
        let body = try JSONSerialization.data(withJSONObject: ["model": configuration.model, "stream": true, "messages": messages])
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        try Task.checkCancellation()
        let raw = try await completion(configuration, body)
        try Task.checkCancellation()
        guard raw.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        let result = try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
        let summary = result.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = summary.flatMap { $0.isEmpty ? nil : StorySummaryDraft(sessionID: sessionID, turnID: turn.id, text: $0) }
        guard draft != nil || !(result.entries ?? []).isEmpty else { throw StoryGenerationError.incomplete }
        try await store.applyStoryAnalysis(result.entries ?? [], originals: local, sessionID: sessionID, summary: draft)
        return draft
    }
}
