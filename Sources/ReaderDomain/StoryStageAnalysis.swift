import Foundation

extension StoryBranchAnalysis {
    static let defaultInstruction = """
        根据上次摘要、既有事实账本、角色外观档案和本段已提交的行动与正文，整理本分支阶段摘要，提取防吃书事实与角色认知，并仅在主角或配角发生明确常驻换装、更换/获得标志武器法宝、持久容貌变化或新重要配角确立特征时记录视觉更新。
        仅返回 JSON（不要附加解释文字）：
        {"summary":"阶段剧情摘要（保留关键事件、真实因果与各角色已知真相）","entries":[{"content":"世界书事实","keywords":["触发词"]}],"continuityFacts":[{"kind":"establishedFact|characterBelief|causalAttribution|relationshipShift","subject":"角色名或事件名","detail":"已确立的事实、事件真实原因或该角色已经知晓/猜到的真相"}],"visualUpdates":[{"name":"角色名","aliases":["英文名或别称"],"isProtagonist":false,"appearance":"仅在新增角色或出现持久容貌变化（如留疤/白发）时填写，否则省略","outfit":"新的常驻服饰（一次性临时伪装或战损不必覆盖常驻）","weapon":"新的常用武器或法宝（未更换时省略）","changeReason":"变化原因简述"}],"alteredCanon":["若本段改写了原著重要前提/截胡机缘/阻止暗算或改变原著人物命运，每条一句话概括；无新增可省略或[]"],"canonHorizonSignal":"advance或hold（本阶段已收束/转场/原著桥段改写完填advance，正深入当前事件填hold，不确定可省略）","offstageUpdates":[{"actorName":"场外角色名","goal":"正在推进的明确计划、约定或暗线","progress":"本段新进展或时间节点","revealThrough":"可经由何种传闻/痕迹被玩家察觉","resolved":false}]}
        可选顶层 stateAnchor 对象：currentTime、currentLocation 为字符串；presentCharacters、keyItems 为本幕结束时的完整名单与重要随身物品数组，不含背景摆设。未知字段省略。
        visualUpdates 仅含玩家已知且能从本段印证的人物变化。明确的性别 gender、年龄 age、外貌年龄 apparentAge、种族 species、五官 face、发色 hairColor、瞳色 eyeColor 分项填写。缺失的事实留空，不根据姓名、职业、衣装猜性别年龄，不记录未揭晓的身份或死讯。
        visualUpdates 也可单独记录角色定位 roleTag、备注 notes、印象 favorabilityImpression。好感变化需列明具体事件 favorabilityReason 和 favorabilityTier（hostile/wary/stranger/friendly/trusted/intimate）。
        仅记录本段玩家可知的内容。不要把幕后计划、私密资料、未揭晓的真相或其他任务的材料写入任何字段。标为转述的内容只能按角色听闻描述，不当作已证实的事实。
        更新已有世界书条目时附其 id；新增时省略 id。严禁编造或推翻前文已确立事实；visualUpdates 无变化时返回空数组 []。
        若本段剧情明显改写了原著重要前提、夺走原著机缘、阻止关键事件或导致原著人物命运巨变，可附可选顶层字段 alteredCanon（字符串数组，每条一句话概括本段新增的已改写因果；已在 knownAlteredCanon 中的不必重复）；若本段已自然收束当前阶段、发生明确转场或当前原著桥段已改写完毕，可附可选顶层字段 canonHorizonSignal（"advance" 或 "hold"，不确定时省略）；若本段正文出现了明确的场外人物持续行动/倒计时约定或推进了 knownOffstageThreads 中的进展/完结（resolved:true），可附可选顶层字段 offstageUpdates（无明确变化时省略或 []）。
        """


    /// Build the exact user JSON without spending a request. Only the selected
    /// speaker's visible sides of committed turns are source material.
    static func prepare(turn: StoryTurn, interval: Int, sessionID: UUID, store: LibraryStore,
                        customPromptTemplate: String? = nil, defaults: UserDefaults = .standard,
                        owner expectedOwner: StorySession? = nil, compactPriorTurns: Bool = false) async throws -> Prepared {
        try Task.checkCancellation()
        let stored = try await store.storyCastSnapshot(sessionID)
        let owner = expectedOwner ?? stored
        guard owner.isSameCast(as: stored) else { throw StoryTurnError.staleCount }
        let history = try await store.storyAnalysisHistory(sessionID: sessionID)
        guard history.turns.last(where: { !$0.isSystem }) == turn else { throw StoryTurnError.staleCount }
        let heard = owner.heardTurns(history.turns)
        let masked = heard.contains(where: \.isHearingProjection)
        let hearingRules = history.turns.contains {
            $0.envelope?.userHearing?.values.contains(where: { $0 != .direct }) == true ||
            $0.envelope?.replyHearing?.values.contains(where: { $0 != .direct }) == true
        }
        // Choose the requested interval before applying hearing restrictions.
        // An absent turn must not silently pull older text into a narrow window.
        let window = history.turns.indices.filter { !history.turns[$0].isSystem }.suffix(max(1, interval))
        var turns: [[String:Any]] = []
        var scene = ""
        var notes: [StoryIllustrationSource:String] = [:]
        var canShare = customPromptTemplate == nil && !masked && !hearingRules && owner.speakerKnowledge.isEmpty
        for index in window {
            try Task.checkCancellation()
            let source = heard[index]
            guard !source.isSystem, source.messageKind != .ooc else { continue }
            let action = source.userText ?? ""
            let narration = source.assistantText ?? ""
            if StoryStagePrivacy.hasPrivateMaterial(action) || StoryStagePrivacy.hasPrivateMaterial(narration) {
                canShare = false
            }
            let player = StoryStagePrivacy.prose(action)
            var reply = StoryStagePrivacy.prose(narration)
            guard !player.isEmpty || !reply.isEmpty else { continue }
            var item: [String:Any] = ["sequence": source.sequence, "action": player]
            // Only an older, fully heard reply can use its own verified scene
            // note. The latest turn, player choices and custom protocols stay intact.
            if compactPriorTurns, canShare, source.sequence < turn.sequence, !reply.isEmpty {
                let identity = StoryIllustrationSource(turn:source)
                if let note = StoryStagePrivacy.sceneSummary(for:identity, owner:owner, defaults:defaults),
                   StoryContextBudget.estimate(note) < StoryContextBudget.estimate(reply) {
                    notes[identity] = note
                    reply = note
                    item["narrationSource"] = "本幕公开场记"
                }
            }
            item["narration"] = reply
            if source.isHearingProjection {
                if source.playerName == "转述" { item["actionSource"] = "转述" }
                if source.speakerName == "转述" { item["narrationSource"] = "转述" }
            }
            turns.append(item)
            scene += player + "\n" + reply + "\n"
        }
        guard !turns.isEmpty else { throw StoryGenerationError.incomplete }
        let baseline = StoryStageBaseline(owner: owner, sequence: turn.sequence, defaults: defaults)
        var prior = ""
        var local: [StoryWorldBookRecord] = []
        var visuals: [StoryStagePrivacy.Person] = []
        var ledger: [StoryStagePrivacy.Fact] = []
        // An earlier mask also restricts later derivative material. Never
        // reconstruct that missing context from a full-branch summary or lore.
        if !masked {
            let saved = try await store.savedStorySummaries(sessionID: sessionID)
            let visible = Set(heard.lazy.filter { !$0.isSystem && $0.messageKind != .ooc }.map(\.id))
            if let last = saved.last(where: { visible.contains($0.turnID) }) {
                prior = StoryStagePrivacy.prose(last.text)
                if StoryStagePrivacy.hasPrivateMaterial(last.text) { canShare = false }
            }
            let all = try await store.storyWorldBookEntries(sessionID: sessionID)
            local = StoryStagePrivacy.records(all, for: owner)
            if local.count != all.filter({ $0.sessionID == sessionID.uuidString && $0.enabled }).count {
                canShare = false
            }
            for fact in baseline.facts where fact.effectiveTurnIndex <= turn.sequence &&
                (fact.turnSequence ?? 0) <= turn.sequence {
                guard let value = StoryStagePrivacy.Fact(fact, through: turn.sequence) else {
                    canShare = false
                    continue
                }
                ledger.append(value)
            }
            for sheet in baseline.relevant(to: scene) {
                guard let person = StoryStagePrivacy.Person(sheet, through: turn.sequence) else {
                    canShare = false
                    continue
                }
                visuals.append(person)
            }
        }
        var context: [String:Any] = [
            "priorSummary": prior, "knownContinuity": ledger.map(\.context),
            "knownVisuals": visuals.map(\.context), "turns": turns,
            "entries": local.map { ["id": $0.id, "content": $0.content, "keywords": $0.keywords] as [String:Any] }
        ]
        if !masked, !owner.isPureTavern, !owner.isStandalone {
            let divergence = StoryDivergenceStore.load(sessionID: sessionID, defaults: defaults)
            let publicAltered = divergence.alteredCauses.compactMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, StoryStagePrivacy.prose(trimmed) == trimmed else { return nil }
                return trimmed
            }
            if !publicAltered.isEmpty {
                context["knownAlteredCanon"] = publicAltered
            }
            let publicThreads: [[String: Any]] = divergence.offstageThreads.compactMap { thread in
                guard !thread.resolved else { return nil }
                let actor = thread.actorName.trimmingCharacters(in: .whitespacesAndNewlines)
                let goal = thread.goal.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !actor.isEmpty, !goal.isEmpty,
                      StoryStagePrivacy.prose(actor) == actor,
                      StoryStagePrivacy.prose(goal) == goal else { return nil }
                let progress = thread.progress.trimmingCharacters(in: .whitespacesAndNewlines)
                let reveal = thread.revealThrough.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (progress.isEmpty || StoryStagePrivacy.prose(progress) == progress),
                      (reveal.isEmpty || StoryStagePrivacy.prose(reveal) == reveal) else { return nil }
                return ["actorName": actor, "goal": goal, "progress": progress, "revealThrough": reveal]
            }
            if !publicThreads.isEmpty {
                context["knownOffstageThreads"] = publicThreads
            }
        }
        if compactPriorTurns, notes.isEmpty { throw StoryGenerationError.budget }
        if canShare {
            let identity = StoryIllustrationSource(turn:turn)
            if let summary = StoryStagePrivacy.sceneSummary(for:identity, owner:owner, defaults:defaults),
               !StoryStagePrivacy.repeatsSummary(summary, at:turn.sequence, in:turns) {
                context["sceneSummary"] = summary
                notes[identity] = summary
            }
        }
        let input = try JSONSerialization.data(withJSONObject: context, options: .sortedKeys)
        guard input.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        let caution = compactPriorTurns ? "\n标为「本幕公开场记」的旧回复已用公开摘要代替。保留转述与不确定性，不当作逐字引文，不据此猜测未提及的细节。" : ""
        let prepared = Prepared(instructions: customPromptTemplate ?? (defaultInstruction + caution),
                                input: String(decoding: input, as: UTF8.self), canShare: canShare,
                                revision: history.revision, owner: owner, turn: turn, count: history.turns.count,
                                destination: .init(defaults: defaults), baseline: baseline,
                                disclosed:Set(visuals), ledger:Set(ledger), local:local,
                                notes:notes)
        try await prepared.validate(store: store)
        return prepared
    }

    struct Prepared: Sendable {
        let instructions: String
        let input: String
        let canShare: Bool
        let revision: Int
        fileprivate let owner: StorySession
        fileprivate let turn: StoryTurn
        fileprivate let count: Int
        fileprivate let destination: StoryAnalysisPublication.Destination
        fileprivate let baseline: StoryStageBaseline
        fileprivate let disclosed: Set<StoryStagePrivacy.Person>
        fileprivate let ledger: Set<StoryStagePrivacy.Fact>
        fileprivate let local: [StoryWorldBookRecord]
        fileprivate let notes: [StoryIllustrationSource:String]

        func body(configuration: StoryModelConfiguration) throws -> Data {
            let messages = [["role": "system", "content": instructions], ["role": "user", "content": input]]
            let body = try JSONSerialization.data(withJSONObject: [
                "model": configuration.model, "stream": configuration.runtime.streamEnabled, "messages": messages
            ], options: .sortedKeys)
            guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
            return body
        }

        func validate(store: LibraryStore, beforeSending: Bool = true) async throws {
            try Task.checkCancellation()
            if !local.isEmpty {
                let all = try await store.storyWorldBookEntries(sessionID: owner.id)
                let allowed = StoryStagePrivacy.records(all, for: owner)
                let current = Dictionary(allowed.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                guard current.count == allowed.count, local.allSatisfy({ current[$0.id] == $0 }) else {
                    throw StoryTurnError.staleCount
                }
            }
            try await store.validateStoryAnalysis(owner: owner, revision: revision, count: count)
            try Task.checkCancellation()
            // The SQLite read may wait on another writer. Re-read the public
            // fields from defaults after that suspension, right before send.
            for (identity, text) in notes {
                try Task.checkCancellation()
                if StoryStagePrivacy.sceneSummary(for:identity, owner:owner, defaults:destination.defaults) != text {
                    throw StoryTurnError.staleCount
                }
            }
            if !disclosed.isEmpty {
                let ids = Set(disclosed.map(\.id))
                let current = StoryCharacterVisualStore.load(sessionID: owner.id, defaults: destination.defaults)
                let known = StoryPeople.project(session: owner, sheets: current)
                if beforeSending {
                    let people = known.lazy.filter { ids.contains($0.id) }.compactMap {
                        StoryStagePrivacy.Person($0, through: turn.sequence)
                    }
                    guard disclosed.isSubset(of: Set(people)) else { throw StoryTurnError.staleCount }
                } else {
                    guard ids.isSubset(of: Set(known.map(\.id))) else { throw StoryTurnError.staleCount }
                }
            }
            if beforeSending, !ledger.isEmpty {
                let ids = Set(ledger.map(\.id))
                let current = StoryContinuityLedgerStore.load(sessionID: owner.id, defaults: destination.defaults)
                let facts = current.lazy.filter { ids.contains($0.id) }.compactMap {
                    StoryStagePrivacy.Fact($0, through: turn.sequence)
                }
                guard ledger.isSubset(of: Set(facts)) else { throw StoryTurnError.staleCount }
            }
            try Task.checkCancellation()
        }

        /// Apply just the stage object. A lore-, continuity- or visual-only
        /// result is a successful write with no summary draft.
        func apply(_ raw: String, store: LibraryStore,
                   settlement: StoryStageSettlement? = nil) async throws -> StorySummaryDraft? {
            try await validate(store: store, beforeSending: false)
            let result = try StoryStagePrivacy.reply(raw, publicInput:input)
            let sessionID = owner.id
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
            let visualProposals: [StoryCharacterVisualUpdate] = (result.visualUpdates ?? []).compactMap { item in
                guard item.known else { return nil }
                let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                let fields = item.fields.filter { key, value in
                    StoryPersonField(rawValue: key) != nil &&
                        !StoryPersonDossier.unknownValues.contains(StoryPeople.key(value))
                }
                return StoryCharacterVisualUpdate(
                    name: name,
                    aliases: item.aliases ?? [],
                    isProtagonist: item.isProtagonist,
                    appearance: item.appearance, fields: fields,
                    outfit: item.outfit,
                    weapon: item.weapon,
                    changeReason: item.changeReason, roleTag: StoryStagePrivacy.nonempty(item.roleTag),
                    notes: StoryStagePrivacy.nonempty(item.notes), favorabilityTier: item.favorabilityTier,
                    favorabilityImpression: StoryStagePrivacy.nonempty(item.favorabilityImpression),
                    favorabilityReason: item.favorabilityReason
                )
            }
            let extractedVisuals = visualProposals.filter(StoryStageBaseline.hasUpdate)
            let anchor = result.stateAnchor
            let time = StoryStagePrivacy.nonempty(anchor?.currentTime)
            let location = StoryStagePrivacy.nonempty(anchor?.currentLocation)
            let hasAnchor = time != nil || location != nil || anchor?.presentCharacters != nil || anchor?.keyItems != nil
            let allowCanonSandbox = !owner.isPureTavern && !owner.isStandalone
            let alteredCanon: [String] = allowCanonSandbox
                ? (result.alteredCanon ?? []).compactMap(StoryStagePrivacy.nonempty)
                : []
            let rawSignal = result.canonHorizonSignal?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let canonSignal: String? = (allowCanonSandbox && (rawSignal == "advance" || rawSignal == "hold")) ? rawSignal : nil
            let offstageUpdates: [StoryOffstageThread] = allowCanonSandbox
                ? (result.offstageUpdates ?? []).compactMap { item -> StoryOffstageThread? in
                    guard let actor = StoryStagePrivacy.nonempty(item.actorName),
                          let goal = StoryStagePrivacy.nonempty(item.goal) else { return nil }
                    return StoryOffstageThread(
                        actorName: actor,
                        goal: goal,
                        progress: StoryStagePrivacy.nonempty(item.progress) ?? "",
                        revealThrough: StoryStagePrivacy.nonempty(item.revealThrough) ?? "",
                        resolved: item.resolved ?? false
                    )
                }
                : []
            guard draft != nil || !(result.entries ?? []).isEmpty || !extractedFacts.isEmpty || !extractedVisuals.isEmpty || hasAnchor || !alteredCanon.isEmpty || canonSignal != nil || !offstageUpdates.isEmpty else {
                throw StoryGenerationError.incomplete
            }
            let delta = (!extractedFacts.isEmpty || hasAnchor)
                ? StoryContinuityLedgerDelta(facts: extractedFacts, currentTime: time, currentLocation: location,
                                             presentCharacters: anchor?.presentCharacters, keyItems: anchor?.keyItems)
                : nil
            let publication = StoryAnalysisPublication(destination: destination, delta: delta,
                visuals: extractedVisuals.map(StoryCharacterVisualStore.PreparedUpdate.init), baseline: baseline,
                alteredCanon: alteredCanon, canonHorizonSignal: canonSignal,
                offstageUpdates: offstageUpdates, allowCanonSandbox: allowCanonSandbox)
            guard draft != nil || !(result.entries ?? []).isEmpty || publication.delta != nil || !publication.visuals.isEmpty || !alteredCanon.isEmpty || canonSignal != nil || !offstageUpdates.isEmpty else {
                throw StoryTurnError.staleCount
            }
            try await store.applyStoryAnalysis(result.entries ?? [], originals: local, sessionID: sessionID, summary: draft,
                                               expectedTurn: turn, revision: revision, owner: owner,
                                               count: count, publication: publication, settlement: settlement)
            return draft
        }
    }
}
