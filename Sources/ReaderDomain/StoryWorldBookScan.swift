import Foundation

extension StoryWorldBook {
    public struct ScanContext: Sendable {
        var user = "", character = "", opening = "", openingName = ""
        private var names: Set<String> = [], tags: Set<String> = []
        var persona = "", description = "", personality = "", scenario = "", note = "", creatorNotes = ""
        var generationType: StoryGenerationType
        var identity: ActiveIdentity?
        private var disabledPositions: Set<Position> = []

        public init(session: StorySession, generationType: StoryGenerationType = .normal,
                    presetEntries: [StoryPresetEntry] = []) {
            let card = session.speakerCard
            identity = ActiveIdentity(session, includesSpeaker: generationType != .impersonate)
            self.generationType = generationType
            // An omitted marker uses its legacy insertion point. A declared marker
            // suppresses that route only if every applicable copy is switched off.
            var enabledPositions: Set<Position> = []
            for entry in presetEntries where entry.injectionTriggers.isEmpty || entry.injectionTriggers.contains(generationType.rawValue) {
                let position: Position
                switch entry.slot {
                case .worldInfoBefore: position = .beforePreset
                case .worldInfoAfter: position = .afterPreset
                default: continue
                }
                if entry.enabled { enabledPositions.insert(position) }
                else { disabledPositions.insert(position) }
            }
            disabledPositions.subtract(enabledPositions)
            user = session.playerName
            character = session.characterName
            opening = session.displayOpening ?? ""
            openingName = session.openingSpeakerName
            // A character filter follows the current card. Other present members
            // still belong to the group, but cannot match on the speaker's behalf.
            if !character.isEmpty { names.insert(character) }
            if let name = card?.name, !name.isEmpty { names.insert(name) }
            tags = Set((card?.tags ?? []).filter { !$0.isEmpty })
            persona = session.personaText
            description = card?.description ?? ""
            personality = card?.personality ?? ""
            scenario = card?.scenario ?? ""
            note = card?.depthPrompt?.prompt ?? ""
            creatorNotes = card?.creatorNotes ?? ""
        }

        init() { generationType = .normal }

        func disabledByPreset(_ entry: Entry) -> Bool {
            !entry.spoilerGuard && entry.triggers.injectionDepth == nil && entry.triggers.outletName == nil
                && disabledPositions.contains(entry.position)
        }

        func accepts(_ triggers: Triggers) -> Bool {
            if let types = triggers.generationTypes, !types.isEmpty,
               !types.contains(where: { $0.lowercased() == generationType.rawValue }) { return false }
            let filters = triggers.filterNames ?? [], tagFilters = triggers.filterTags ?? []
            if triggers.excludeFilter == true {
                return names.isDisjoint(with: filters) && tags.isDisjoint(with: tagFilters)
            }
            return (filters.isEmpty || !names.isDisjoint(with: filters))
                && (tagFilters.isEmpty || !tags.isDisjoint(with: tagFilters))
        }

        func sources(_ triggers: Triggers) -> [ScanFragment] {
            var text: [ScanFragment] = []
            if triggers.matchPersona == true { text.append(.init(kind: .persona, text: persona)) }
            if triggers.matchDescription == true { text.append(.init(kind: .description, text: description)) }
            if triggers.matchPersonality == true { text.append(.init(kind: .personality, text: personality)) }
            if triggers.matchScenario == true { text.append(.init(kind: .scenario, text: scenario)) }
            if triggers.matchNote == true { text.append(.init(kind: .depthPrompt, text: note)) }
            if triggers.matchCreatorNotes == true { text.append(.init(kind: .creatorNotes, text: creatorNotes)) }
            return text.filter { !$0.text.isEmpty }
        }
    }

    /// Only the local preview opts into source excerpts. Generation records ordinal evidence only.
    public struct MatchEvidence: Equatable, Sendable, Identifiable {
        public enum Reason: String, Sendable {
            case accepted, disabled, noMatch, secondary, delay, cooldown, recursion, filter
            case probability, group, budget, invalidRegex, guarded
        }
        public var id: Int { entryIndex }
        public let entryIndex: Int
        public let recordID: String?
        public internal(set) var reason: Reason
        public internal(set) var disabledByPreset = false
        public internal(set) var outsideOwner = false
        public internal(set) var round = 0
        public internal(set) var matchedKeyIndices: [Int] = []
        public internal(set) var estimatedTokens = 0
        public internal(set) var origins: [MatchOrigin] = []
    }

    private struct ScanCandidate {
        let index: Int, score: Int, sticky: Bool
    }

    /// Compatibility for explicit native callers that supplied only complete turns.
    func references(turns: [StoryTurn], action: String,
                    rollPercent: () -> Int = { Int.random(in: 0..<100) }) -> References {
        references(turns: turns, action: action, context: nil, rollPercent: rollPercent)
    }

    func references(turns: [StoryTurn], action: String, context: ScanContext?, tokenBudget: Int? = nil,
                    excludingSecrets: Set<String> = [], captureOrigins: Bool = false,
                    tokenCost: (String) -> Int = StoryContextBudget.estimate,
                    rollPercent: () -> Int = { Int.random(in: 0..<100) }) -> References {
        var result = References()
        result.evidence = entries.indices.map { index in
            let entry = entries[index]
            let outsideOwner = !entry.matchesOwner(context?.identity)
            let enabled = !outsideOwner && isEnabled(entry)
            let suppressed = enabled && context?.disabledByPreset(entry) == true
            return .init(entryIndex: index, recordID: entry.recordID,
                         reason: enabled && !suppressed ? .noMatch : .disabled,
                         disabledByPreset: suppressed, outsideOwner: outsideOwner)
        }
        // Filter before recursion levels, group arbitration, timer updates and both budgets.
        let ordered = entries.indices.filter { result.evidence[$0].reason != .disabled && !entries[$0].content.isEmpty }
            .sorted { entries[$0].order < entries[$1].order }
        guard !ordered.isEmpty else { return result }
        let messages = ScanHistory(turns: turns, action: action, context: context)
        let secrets = excludingSecrets.union(ordered.compactMap { entries[$0].spoilerGuard ? entries[$0].content : nil })
        var remaining = max(0, characterBudget), tokens = max(0, tokenBudget ?? Int.max)
        var bookUsage: [String: Int] = [:]
        var attempted = Set<Int>(), accepted = Set<Int>(), claimed = Set<String>()
        var prior = [ScanFragment](), accumulated = [ScanFragment]()
        var round = 0
        let levels = Set(ordered.compactMap { index -> Int? in
            let triggers = entries[index].triggers
            return triggers.delayUntilRecursion == true ? triggers.recursionLevel ?? 1 : nil
        }).sorted()
        var level = 0
        let matcher = StoryWorldKeywordMatcher()
        // Only a new accepted body or a previously unvisited delay level can cause another pass.
        while true {
            var candidates = [ScanCandidate](), next = [ScanFragment]()
            for index in ordered where !attempted.contains(index) {
                let entry = entries[index], t = entry.triggers
                let modern = t.messageDepth == true && context != nil
                if !entry.spoilerGuard && secrets.contains(entry.content) {
                    attempted.insert(index)
                    result.evidence[index].reason = .guarded
                    continue
                }
                if context?.accepts(t) == false { result.evidence[index].reason = .filter; continue }
                if (modern ? messages.count : turns.count) < t.delay { result.evidence[index].reason = .delay; continue }
                if !claimed.isDisjoint(with: t.effectiveScoringGroups) { result.evidence[index].reason = .group; continue }
                var sticky = false
                if let id = entry.recordID, let start = lastActivation[id], turns.count >= start {
                    let elapsed = modern ? messages.elapsed(since: start) : turns.count - start
                    let span = max(0, t.sticky)
                    sticky = elapsed < span
                    if !sticky && elapsed - span < t.cooldown { result.evidence[index].reason = .cooldown; continue }
                }
                if !sticky && t.delayUntilRecursion == true &&
                    (round == 0 || level >= levels.count || (t.recursionLevel ?? 1) > levels[level]) {
                    result.evidence[index].reason = .recursion
                    continue
                }
                if round > 0 && (t.recursive == false || (modern ? t.excludeRecursion == true : entry.preventRecursion)) { continue }
                let active = sticky || entry.constant
                let depth = max(0, entry.scanDepth ?? scanDepth)
                var score = 0
                if !active || !t.effectiveScoringGroups.isEmpty {
                    let scan: [ScanText]
                    if modern {
                        let base = messages.suffix(depth)
                        let extra = context?.sources(t) ?? []
                        let fragments = base + extra + accumulated
                        if fragments.isEmpty && !active { continue }
                        scan = [ScanText(fragments, named: t.includeNames != false, captureOrigins: captureOrigins)]
                    } else if round == 0 {
                        scan = [ScanText(messages.nativeSuffix(depth), captureOrigins: captureOrigins)]
                    } else {
                        // Legacy filters evaluated each accepted body separately.
                        scan = prior.map { ScanText([$0], captureOrigins: captureOrigins) }
                    }
                    guard var best = scan.first else { continue }
                    var match = matcher.match(entry, text: best.text, captureOrigins: captureOrigins)
                    for body in scan.dropFirst() {
                        let other = matcher.match(entry, text: body.text, captureOrigins: captureOrigins)
                        if (other.score ?? -1) > (match.score ?? -1) { match = other; best = body }
                    }
                    result.evidence[index].matchedKeyIndices = match.indices
                    if captureOrigins { result.evidence[index].origins = best.origins(match.spans) }
                    if let scoreValue = match.score { score = scoreValue }
                    else if !active {
                        result.evidence[index].reason = match.failure
                        continue
                    }
                }
                result.evidence[index].round = round
                result.evidence[index].estimatedTokens = max(0, tokenCost(entry.content))
                guard fits(entry, evidence: result.evidence[index], characters: remaining, tokens: tokens, usage: bookUsage) else {
                    attempted.insert(index)
                    result.evidence[index].reason = .budget
                    continue
                }
                candidates.append(.init(index: index, score: score, sticky: sticky))
            }
            let winners = groupWinners(candidates, rollPercent: rollPercent)
            // Highest ST priority is admitted first under pressure. Output remains in insertion
            // order. Native entries keep their existing, ascending priority contract.
            if context != nil {
                candidates.sort { left, right in
                    let l = entries[left.index], r = entries[right.index]
                    let lST = l.triggers.messageDepth == true, rST = r.triggers.messageDepth == true
                    if lST != rST { return !lST }
                    if !lST { return l.order < r.order }
                    if left.sticky != right.sticky { return left.sticky }
                    if l.constant != r.constant { return l.constant }
                    return l.order > r.order
                }
            }
            for candidate in candidates {
                let index = candidate.index, entry = entries[index], t = entry.triggers
                if !t.effectiveScoringGroups.allSatisfy({ winners[$0] == index }) {
                    result.evidence[index].reason = .group
                    continue
                }
                attempted.insert(index)
                guard fits(entry, evidence: result.evidence[index], characters: remaining, tokens: tokens, usage: bookUsage) else {
                    result.evidence[index].reason = .budget
                    continue
                }
                guard candidate.sticky || t.useProbability == false ||
                    (entry.probability > 0 && (entry.probability == 100 || rollPercent() < entry.probability)) else {
                    result.evidence[index].reason = .probability
                    continue
                }
                claimed.formUnion(t.effectiveScoringGroups)
                if !candidate.sticky, let id = entry.recordID, t.sticky > 0 || t.cooldown > 0 {
                    result.newActivations.insert(id)
                }
                accepted.insert(index)
                remaining -= entry.content.count
                if t.ignoreBudget != true {
                    let size = result.evidence[index].estimatedTokens
                    tokens -= size
                    bookUsage[entry.groupName ?? "", default: 0] += size
                }
                result.evidence[index].reason = entry.spoilerGuard ? .guarded : .accepted
                if !entry.spoilerGuard, !secrets.contains(entry.content) { result.activationOrder.append(index) }
                let prevents = t.messageDepth == true && context != nil ? entry.preventRecursion : t.excludeRecursion == true
                if t.recursive != false && !prevents && !secrets.contains(entry.content) {
                    next.append(.init(kind: .recursion, text: entry.content, parentEntry: index, parentID: entry.recordID))
                }
            }
            if next.isEmpty {
                if round == 0 || level + 1 >= levels.count { break }
                level += 1
            } else {
                prior = next
                accumulated += next
            }
            round += 1
        }
        for index in ordered where accepted.contains(index) {
            let entry = entries[index]
            if entry.spoilerGuard { result.guarded.append(entry.content) }
            else if secrets.contains(entry.content) { continue }
            else if let outlet = entry.triggers.outletName {
                if !outlet.isEmpty {
                    let old = result.outlets[outlet]
                    result.outlets[outlet] = old.map { $0 + "\n" + entry.content } ?? entry.content
                }
            } else if let depth = entry.triggers.injectionDepth {
                let message = StoryModelMessage(role: entry.triggers.injectionRole ?? "system", content: entry.content)
                result.atDepth.append((depth, entry.order, message))
            } else { result.ordinary[entry.position, default: []].append(.init(role: "system", content: entry.content)) }
        }
        return result
    }

    private func fits(_ entry: Entry, evidence: MatchEvidence, characters: Int, tokens: Int, usage: [String: Int]) -> Bool {
        guard entry.content.count <= characters else { return false }
        if entry.triggers.ignoreBudget == true { return true }
        let cost = evidence.estimatedTokens
        guard cost <= tokens else { return false }
        if let cap = entry.triggers.bookTokenBudget, cap > 0 {
            return cost <= cap - (usage[entry.groupName ?? ""] ?? 0)
        }
        return true
    }

    private func groupWinners(_ candidates: [ScanCandidate], rollPercent: () -> Int) -> [String: Int] {
        var memberships: [String: [ScanCandidate]] = [:]
        for candidate in candidates {
            for group in entries[candidate.index].triggers.effectiveScoringGroups {
                memberships[group, default: []].append(candidate)
            }
        }
        var winners: [String: Int] = [:]
        for name in memberships.keys.sorted() {
            guard var pool = memberships[name] else { continue }
            if pool.contains(where: \.sticky) { pool.removeAll { !$0.sticky } }
            if !pool.contains(where: { entries[$0.index].triggers.messageDepth == true }) {
                winners[name] = pool.max { left, right in
                    let l = entries[left.index].triggers, r = entries[right.index].triggers
                    if (l.groupOverride == true) != (r.groupOverride == true) { return r.groupOverride == true }
                    if left.score != right.score { return left.score < right.score }
                    return (l.groupWeight ?? 100) < (r.groupWeight ?? 100)
                }?.index
                continue
            }
            if pool.contains(where: { entries[$0.index].triggers.useGroupScoring != false }) {
                let best = pool.map(\.score).max()
                pool.removeAll { $0.score != best }
            }
            let preferred = pool.filter { entries[$0.index].triggers.groupOverride == true }
            if !preferred.isEmpty {
                winners[name] = preferred.max { entries[$0.index].order < entries[$1.index].order }?.index
                continue
            }
            if pool.count > 1 && pool.contains(where: { entries[$0.index].triggers.messageDepth == true }) {
                let weights = pool.map { Double(max(0, entries[$0.index].triggers.groupWeight ?? 100)) }
                var position = Double(rollPercent()) * weights.reduce(0, +) / 100
                for (item, weight) in zip(pool, weights) {
                    position -= weight
                    if position < 0 { winners[name] = item.index; break }
                }
            } else {
                winners[name] = pool.max {
                    (entries[$0.index].triggers.groupWeight ?? 100) < (entries[$1.index].triggers.groupWeight ?? 100)
                }?.index
            }
        }
        return winners
    }

    private struct ScanHistory {
        let turns: [StoryTurn]
        let action: String
        var messages = [ScanFragment]()
        var starts: [Int: Int] = [:]
        var count: Int { messages.count }

        init(turns: [StoryTurn], action: String, context: ScanContext?) {
            self.turns = turns.filter { !$0.isSystem }
            self.action = action
            guard let context else { return }
            if !context.opening.isEmpty { messages.append(.init(kind: .opening, text: context.opening, speaker: context.openingName)) }
            for turn in turns {
                if turn.isSystem {
                    starts[turn.sequence] = messages.count
                    continue
                }
                if let text = turn.userText {
                    messages.append(.init(kind: .player, text: text, sequence: turn.sequence, speaker: turn.playerName ?? context.user))
                }
                starts[turn.sequence] = messages.count
                if let text = turn.assistantText {
                    messages.append(.init(kind: .assistant, text: text, sequence: turn.sequence, speaker: turn.speakerName ?? context.character))
                }
            }
            if !action.isEmpty { messages.append(.init(kind: .currentInput, text: action, speaker: context.user)) }
        }

        func elapsed(since sequence: Int) -> Int {
            max(0, count - (starts[sequence] ?? count))
        }

        func suffix(_ depth: Int) -> [ScanFragment] { Array(messages.suffix(depth)) }

        func nativeSuffix(_ depth: Int) -> [ScanFragment] {
            var parts = [ScanFragment(kind: .currentInput, text: action)]
            for turn in turns.suffix(depth) {
                if let text = turn.userText {
                    parts.append(.init(kind: .player, text: text, sequence: turn.sequence, speaker: turn.playerName))
                }
                if let text = turn.assistantText {
                    parts.append(.init(kind: .assistant, text: text, sequence: turn.sequence, speaker: turn.speakerName))
                }
            }
            return parts
        }
    }
}
