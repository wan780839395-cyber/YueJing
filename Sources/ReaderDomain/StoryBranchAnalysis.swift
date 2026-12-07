import Foundation

/// The model may suggest facts, never their branch or owning turn. An omitted id means insert;
/// an update must refer to a record actually offered in this analysis request.
struct StoryBranchAnalysis: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: String?, content: String, keywords: [String]?
    }
    struct ContinuityItem: Decodable, Sendable {
        let kind: String?, subject: String, detail: String
    }
    struct VisualUpdateItem: Decodable, Sendable {
        let name: String
        let aliases: [String]?
        let isProtagonist: Bool?
        let appearance: String?
        let outfit: String?
        let weapon: String?
        let changeReason: String?
    }
    let summary: String?
    let entries: [Entry]?
    let continuityFacts: [ContinuityItem]?
    let visualUpdates: [VisualUpdateItem]?

    static func cleanJSONPayload(_ raw: String) -> String {
        var text = StoryThinkingExtractor.extract(from: raw, allowUnclosed: false).prose
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let newline = text.firstIndex(of: "\n"), text.hasSuffix("```") {
            text = String(text[text.index(after: newline)...].dropLast(3))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first <= last {
            return String(text[first...last])
        }
        return text
    }

    static func run(turn: StoryTurn, interval: Int, sessionID: UUID, store: LibraryStore,
                    customPromptTemplate: String?, configuration: StoryModelConfiguration,
                    defaults: UserDefaults = .standard,
                    completion: StoryCompletion) async throws -> StorySummaryDraft? {
        let turns = try await store.storyTurns(sessionID: sessionID)
            .filter { $0.sequence <= turn.sequence }.suffix(max(1, interval))
        guard turns.last?.id == turn.id else { throw StoryTurnError.staleCount }
        let local = try await store.storyWorldBookEntries(sessionID: sessionID).filter { $0.sessionID == sessionID.uuidString }
        let prior = try await store.savedStorySummaries(sessionID: sessionID).last?.text ?? ""
        let existingLedger = StoryContinuityLedgerStore.load(sessionID: sessionID, defaults: defaults)
        let existingVisuals = StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults)
        let context: [String: Any] = [
            "priorSummary": prior,
            "knownContinuity": existingLedger.map { ["kind": $0.kind.rawValue, "subject": $0.subject, "detail": $0.detail] },
            "knownVisuals": existingVisuals.map {
                [
                    "name": $0.name,
                    "isProtagonist": $0.isProtagonist,
                    "appearance": $0.appearanceTokens,
                    "outfit": $0.outfitTokens,
                    "weapon": $0.weaponAndPropsTokens
                ] as [String: Any]
            },
            "turns": turns.map { ["sequence": $0.sequence, "action": $0.action, "narration": $0.narration] as [String: Any] },
            "entries": local.map { ["id": $0.id, "content": $0.content, "keywords": $0.keywords] as [String: Any] }
        ]
        let defaultInstruction = """
            根据上次摘要、既有事实账本、角色外观档案和本段已提交的行动与正文，整理本分支阶段摘要，提取防吃书事实与角色认知，并仅在主角或配角发生明确常驻换装、更换/获得标志武器法宝、持久容貌变化或新重要配角确立特征时记录视觉更新。
            仅返回 JSON（不要附加解释文字）：
            {"summary":"阶段剧情摘要（保留关键事件、真实因果与各角色已知真相）","entries":[{"content":"世界书事实","keywords":["触发词"]}],"continuityFacts":[{"kind":"establishedFact|characterBelief|causalAttribution|relationshipShift","subject":"角色名或事件名","detail":"已确立的事实、事件真实原因或该角色已经知晓/猜到的真相"}],"visualUpdates":[{"name":"角色名","aliases":["英文名或别称"],"isProtagonist":false,"appearance":"仅在新增角色或出现持久容貌变化（如留疤/白发）时填写，否则省略","outfit":"新的常驻服饰（一次性临时伪装或战损不必覆盖常驻）","weapon":"新的常用武器或法宝（未更换时省略）","changeReason":"变化原因简述"}]}
            更新已有世界书条目时附其 id；新增时省略 id。严禁编造或推翻前文已确立事实；visualUpdates 无变化时返回空数组 []。
            """
        let instruction = customPromptTemplate ?? defaultInstruction
        let input = try JSONSerialization.data(withJSONObject: context)
        let messages = [["role": "system", "content": instruction], ["role": "user", "content": String(decoding: input, as: UTF8.self)]]
        let body = try JSONSerialization.data(withJSONObject: ["model": configuration.model, "stream": configuration.runtime.streamEnabled, "messages": messages])
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        try Task.checkCancellation()
        let raw = try await completion(configuration, body)
        try Task.checkCancellation()
        guard raw.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        let cleaned = cleanJSONPayload(raw)
        let result = try JSONDecoder().decode(Self.self, from: Data(cleaned.utf8))
        let summary = result.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = summary.flatMap { $0.isEmpty ? nil : StorySummaryDraft(sessionID: sessionID, turnID: turn.id, text: $0) }
        let extractedFacts: [StoryContinuityFact] = (result.continuityFacts ?? []).compactMap { item in
            let subject = item.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = item.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !subject.isEmpty, !detail.isEmpty else { return nil }
            return StoryContinuityFact(
                kind: StoryContinuityFact.Kind.fromLooseString(item.kind),
                subject: subject,
                detail: detail,
                turnSequence: turn.sequence,
                locked: false
            )
        }
        let extractedVisuals: [StoryCharacterVisualUpdate] = (result.visualUpdates ?? []).compactMap { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return StoryCharacterVisualUpdate(
                name: name,
                aliases: item.aliases ?? [],
                isProtagonist: item.isProtagonist,
                appearance: item.appearance,
                outfit: item.outfit,
                weapon: item.weapon,
                changeReason: item.changeReason
            )
        }
        guard draft != nil || !(result.entries ?? []).isEmpty || !extractedFacts.isEmpty || !extractedVisuals.isEmpty else {
            throw StoryGenerationError.incomplete
        }
        if draft != nil || !(result.entries ?? []).isEmpty {
            try await store.applyStoryAnalysis(result.entries ?? [], originals: local, sessionID: sessionID, summary: draft)
        }
        if !extractedFacts.isEmpty {
            StoryContinuityLedgerStore.mergeExtracted(extractedFacts, sessionID: sessionID, defaults: defaults)
        }
        if !extractedVisuals.isEmpty {
            StoryCharacterVisualStore.applyPlotVisualUpdates(
                extractedVisuals,
                turnSequence: turn.sequence,
                sessionID: sessionID,
                defaults: defaults
            )
        }
        return draft
    }
}

extension LibraryService {
    /// Explicitly run a stage summary and continuity fact extraction for the latest committed turn.
    /// Prefers the dedicated summary model profile when configured, falling back to the active chat model.
    public func runStoryStageSummary(
        sessionID: UUID,
        configuration: StoryModelConfiguration? = nil,
        interval: Int = 8,
        customPromptTemplate: String? = nil
    ) async throws -> StorySummaryDraft? {
        let turns = try await store.storyTurns(sessionID: sessionID)
        guard let latest = turns.last else { return nil }
        let resolvedConfig: StoryModelConfiguration
        if let configuration {
            resolvedConfig = configuration
        } else if let summaryModel = try? StoryModelVault.loadSummaryConfiguration() {
            resolvedConfig = summaryModel
        } else if let chatModel = try StoryModelVault.load() {
            resolvedConfig = chatModel
        } else {
            throw StoryModelVaultError.configurationChanged
        }
        return try await StoryBranchAnalysis.run(
            turn: latest,
            interval: max(1, interval),
            sessionID: sessionID,
            store: store,
            customPromptTemplate: customPromptTemplate,
            configuration: resolvedConfig
        ) { config, bytes in
            try await StoryModelTransport.complete(configuration: config, body: bytes) { _ in }
        }
    }
}
