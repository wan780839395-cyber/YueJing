import CryptoKit
import Foundation
import TXTCore

public struct StoryWorldDeconstructionContext: Equatable, Sendable {
    public let bookTitle: String
    public let chapterTitles: [String]
    public let openingProse: String
    public let worldSnippets: [String]
    public let worldGenre: StoryWorldGenre

    public init(
        bookTitle: String,
        chapterTitles: [String],
        openingProse: String,
        worldSnippets: [String],
        worldGenre: StoryWorldGenre
    ) {
        self.bookTitle = bookTitle
        self.chapterTitles = Array(chapterTitles.prefix(28))
        self.openingProse = openingProse
        self.worldSnippets = worldSnippets
        self.worldGenre = worldGenre
    }
}

public struct StoryWorldDeconstructionResult: Codable, Equatable, Sendable {
    public struct WorldBookDraft: Identifiable, Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let keywords: [String]
        public let content: String
        public let spoilerGuard: Bool

        public init(id: String = UUID().uuidString, name: String, keywords: [String], content: String, spoilerGuard: Bool = true) {
            self.id = id
            self.name = name
            self.keywords = keywords
            self.content = content
            self.spoilerGuard = spoilerGuard
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let rawID = (try c.decodeIfPresent(String.self, forKey: .id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            id = rawID.isEmpty ? "wb_" + UUID().uuidString : rawID
            name = (try c.decodeIfPresent(String.self, forKey: .name) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let list = try? c.decodeIfPresent([String].self, forKey: .keywords) {
                keywords = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else if let rawStr = try? c.decodeIfPresent(String.self, forKey: .keywords) {
                keywords = rawStr.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else {
                keywords = []
            }
            content = (try c.decodeIfPresent(String.self, forKey: .content) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            spoilerGuard = try c.decodeIfPresent(Bool.self, forKey: .spoilerGuard) ?? true
        }
    }

    public var worldGenre: StoryWorldGenre
    public var worldSummary: String
    public var powerSystem: String
    public var ageSuggestions: [String]
    public var races: [String]
    public var origins: [String]
    public var canonRoles: [String]
    public var realmOptions: [StoryCharacterRealmOption]
    public var keepsakes: [StoryCharacterKeepsake]
    public var exclusiveTraits: [StoryCharacterTrait]
    public var worldBookDrafts: [WorldBookDraft]

    public init(
        worldGenre: StoryWorldGenre,
        worldSummary: String,
        powerSystem: String,
        ageSuggestions: [String],
        races: [String],
        origins: [String],
        canonRoles: [String],
        keepsakes: [StoryCharacterKeepsake],
        realmOptions: [StoryCharacterRealmOption] = [],
        exclusiveTraits: [StoryCharacterTrait] = [],
        worldBookDrafts: [WorldBookDraft] = []
    ) {
        self.worldGenre = worldGenre
        self.worldSummary = worldSummary
        self.powerSystem = powerSystem
        self.ageSuggestions = ageSuggestions
        self.races = races
        self.origins = origins
        self.canonRoles = canonRoles
        self.realmOptions = realmOptions
        self.keepsakes = keepsakes
        self.exclusiveTraits = exclusiveTraits
        self.worldBookDrafts = worldBookDrafts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawGenre = try c.decodeIfPresent(String.self, forKey: .worldGenre) ?? ""
        worldGenre = StoryWorldGenre.fromLabel(rawGenre) ?? .general
        worldSummary = try c.decodeIfPresent(String.self, forKey: .worldSummary) ?? ""
        powerSystem = try c.decodeIfPresent(String.self, forKey: .powerSystem) ?? ""
        ageSuggestions = try c.decodeIfPresent([String].self, forKey: .ageSuggestions) ?? []
        races = try c.decodeIfPresent([String].self, forKey: .races) ?? []
        origins = try c.decodeIfPresent([String].self, forKey: .origins) ?? []
        canonRoles = try c.decodeIfPresent([String].self, forKey: .canonRoles) ?? []
        realmOptions = try c.decodeIfPresent([StoryCharacterRealmOption].self, forKey: .realmOptions) ?? []
        keepsakes = try c.decodeIfPresent([StoryCharacterKeepsake].self, forKey: .keepsakes) ?? []
        exclusiveTraits = try c.decodeIfPresent([StoryCharacterTrait].self, forKey: .exclusiveTraits) ?? []
        worldBookDrafts = try c.decodeIfPresent([WorldBookDraft].self, forKey: .worldBookDrafts) ?? []
    }

    /// Converts deconstructed spoiler-safe worldbook drafts into persistable `StoryWorldBookRecord` entries.
    public func makeWorldBookRecords(bookTitle: String, sessionID: UUID? = nil) -> [StoryWorldBookRecord] {
        let cleanTitle = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = cleanTitle.isEmpty ? "拆书世界书" : "《\(cleanTitle)》· 拆书世界书"
        return worldBookDrafts.enumerated().compactMap { idx, draft in
            let body = draft.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let header = draft.name.isEmpty ? body : "【\(draft.name)】\(body)"
            return StoryWorldBookRecord(
                id: "decon_wb_\(cleanTitle.hashValue)_\(idx)_\(draft.id)",
                sessionID: sessionID,
                keywords: draft.keywords,
                content: header,
                constant: draft.keywords.isEmpty,
                priority: max(1, 50 - idx),
                scanDepth: 4,
                position: .beforeHistory,
                enabled: true,
                groupName: group,
                spoilerGuard: draft.spoilerGuard
            )
        }
    }
}

public enum StoryWorldDeconstructor {
    public static let keywords = ["种族", "血脉", "灵根", "境界", "职业", "途径", "序列", "宗门", "学院", "势力", "出身", "等级", "异能", "魔法", "宗主", "长老", "世家", "传闻", "秘境", "强者"]

    /// Preserves the first `frontKeep` titles intact and evenly samples the rest of the book up to
    /// `maxCount` so multi-volume novels expose mid/late arcs and characters during deconstruction.
    public static func sampleChapterTitles(_ titles: [String], maxCount: Int = 28, frontKeep: Int = 12) -> [String] {
        let cleaned = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard cleaned.count > maxCount, maxCount > 0 else { return cleaned }
        let headCount = min(max(1, frontKeep), maxCount)
        let tailBudget = maxCount - headCount
        var result = Array(cleaned.prefix(headCount))
        guard tailBudget > 0 else { return result }
        let rest = Array(cleaned.dropFirst(headCount))
        if rest.count <= tailBudget {
            result += rest
            return result
        }
        var pickedIndices = Set<Int>()
        for step in 0..<tailBudget {
            let idx = tailBudget == 1
                ? rest.count - 1
                : Int(round(Double(step) * Double(rest.count - 1) / Double(tailBudget - 1)))
            if pickedIndices.insert(idx).inserted {
                result.append(rest[idx])
            }
        }
        return result
    }

    public struct Draft: Sendable {
        public let messages: [StoryModelMessage]
        public let configuration: StoryModelConfiguration
        let body: Data
        let fallback: StoryWorldDeconstructionResult
    }

    private static func startingRealms(for genre: StoryWorldGenre) -> [StoryCharacterRealmOption] {
        let names: [String]
        switch genre {
        case .xianxia: names = ["尚未引气", "练气入门", "筑基修士", "金丹修士"]
        case .wuxiaHistorical: names = ["初入江湖", "习武学徒", "门中好手", "一派名家"]
        case .westernFantasy: names = ["未授职", "见习施法者", "持徽术士", "高阶导师"]
        case .scifiCyber: names = ["平民身份", "见习技师", "持证工程师", "首席专家"]
        case .urbanModern, .mysterySuspense, .general: return []
        }
        let levels = [(0, "从普通人起步", "不得凭空掌握专业能力。"), (3, "初步训练", "熟悉入门技法，复杂挑战仍需援手。"), (8, "能独当一面", "可以处理本阶常见挑战，但不可跳过准备与代价。"), (15, "久经历练", "在本领域有成熟本领，不等于无敌或天然获得他人服从。")]
        return zip(names, levels).enumerated().map { index, item in
            .init(id: "realm_\(genre.rawValue)_\(index)", name: item.0, cost: item.1.0, summary: item.1.1, promptRule: item.1.2)
        }
    }

    public static func offlineFallback(for context: StoryWorldDeconstructionContext) -> StoryWorldDeconstructionResult {
        let genre = context.worldGenre
        let ages = ["少年（十五至十八）", "青年（二十出头）", "壮年（三十上下）", "谜团重重（外貌难辨）"]
        let summary: String
        let power: String
        let races: [String]
        let origins: [String]
        switch genre {
        case .xianxia:
            summary = "灵气与宗门规矩并存的修行天地，凡俗与修士界壁垒分明。"
            power = "练气、筑基、金丹、元婴等境界递进，灵根资质与宗门功法决定起点。"
            races = ["人族", "半妖血脉", "灵族遗孤", "古族旁支"]
            origins = ["边城散修", "小宗门外门弟子", "落魄世家子弟", "药铺学徒"]
        case .wuxiaHistorical:
            summary = "门派林立、朝堂与江湖暗流交错的旧日山河。"
            power = "内功心法、外家拳脚与兵刃轻功，讲求火候、门第与实战经验。"
            races = ["中原汉人", "塞外游牧部族", "南疆苗裔"]
            origins = ["镖局少镖头", "小门派记名弟子", "流落市井的旧勋之后", "茶寮说书人"]
        case .urbanModern:
            summary = "秩序井然却暗藏人情利益纠葛的当代都市。"
            power = "行业资历、人脉关系网、专业技能与现实资源。"
            races = ["普通现代人"]
            origins = ["刚入行的新人", "自由职业者", "老城区小店继承人", "深夜值班从业者"]
        case .westernFantasy:
            summary = "剑与魔法、王国与古老契约交织的奇幻大陆。"
            power = "魔力亲和、斗气骑士阶位与学院派法术体系。"
            races = ["人类", "半精灵", "矮人", "魔裔"]
            origins = ["落魄贵族旁支", "魔法学院旁听生", "边境巡林客", "商队护卫"]
        case .scifiCyber:
            summary = "高墙企业、义体改造与轨道城邦割据的近未来世界。"
            power = "神经接口算力、义体改装等级、黑客权限与武装执照。"
            races = ["自然人", "轻度义体改造者", "合成人", "星港混血后裔"]
            origins = ["下城区维修技师", "离职安保顾问", "地下情报掮客", "走私飞船副手"]
        case .mysterySuspense:
            summary = "表面平静、内里遍布隐秘证词与时间线谜团的现实舞台。"
            power = "现场观察力、物证常识、心理博弈与社会调查渠道。"
            races = ["普通人"]
            origins = ["目击证人", "档案室管理员", "私家调查员", "被牵连的街坊"]
        case .general:
            summary = "围绕开篇风物展开的未知舞台，人物立场与因果正待揭晓。"
            power = "各凭手艺、胆识与人脉周旋立身。"
            races = ["普通人", "外来异客"]
            origins = ["初来此地的旅人", "本地普通居民", "受托办事的使者"]
        }
        let titlePrefix = context.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackDrafts: [StoryWorldDeconstructionResult.WorldBookDraft] = [
            .init(
                id: "wb_world_overview",
                name: titlePrefix.isEmpty ? "开篇世界概览" : "\(titlePrefix) · 世界概览",
                keywords: titlePrefix.isEmpty ? ["世界", "开篇"] : [titlePrefix, "世界观"],
                content: summary,
                spoilerGuard: true
            ),
            .init(
                id: "wb_power_system",
                name: "力量与能力体系",
                keywords: ["境界", "体系", "实力", "能力"],
                content: power,
                spoilerGuard: true
            )
        ]
        return .init(
            worldGenre: genre,
            worldSummary: summary,
            powerSystem: power,
            ageSuggestions: ages,
            races: races,
            origins: origins,
            canonRoles: [],
            keepsakes: Array(StoryCharacterKeepsake.builtInCatalog.prefix(6)),
            realmOptions: startingRealms(for: genre),
            exclusiveTraits: [],
            worldBookDrafts: fallbackDrafts
        )
    }

    public static func prepareDraft(context: StoryWorldDeconstructionContext, configuration defaultConfiguration: StoryModelConfiguration) throws -> Draft {
        let configuration: StoryModelConfiguration = try {
            guard StoryFeatureModelRouting.profileID(for: .deconstruction) != nil else { return defaultConfiguration }
            guard let selected = StoryModelVault.resolveFeatureConfiguration(for: .deconstruction) else { throw StoryModelVaultError.configurationChanged }
            return selected
        }()
        let fallback = offlineFallback(for: context)
        let instruction = """
            你负责为交互式小说做开局三层立体拆书，帮玩家搭建开局前的人设选项。
            规则：
            1. 严格禁止剧透后续主线反转、幕后黑手或结局。
            2. 若前文与设定碎片未交代全，可结合自身对已知公开作品设定的知识库，在不剧透主线的前提下补全常见种族、出身、力量体系与开篇期即可登场的原著角色。
            3. 若外部记忆与本次提供的本地书正文或设定碎片冲突，严格以本地书原文为准！
            4. 输出严格 JSON 对象（不要 Markdown 额外废话），包含字段：
               - worldGenre: 选自 [xianxia, wuxiaHistorical, urbanModern, westernFantasy, scifiCyber, mysterySuspense, general]
               - worldSummary: 2~3 句开篇世界观氛围概括
               - powerSystem: 1~2 句力量或社会能力体系概括
               - ageSuggestions: 3~5 个贴合该作品的年龄段选项
               - races: 2~6 个可选种族/血脉（现代都市写 ["普通现代人"] 即可）
               - origins: 4~6 个贴合开篇的出身背景
               - canonRoles: 0~16 个作品中前中后期会登场或可偶遇的原著重要角色真名（含原著主角、核心配角与反派；没有可为空数组）
               - realmOptions: 按作品实际力量或社会体系列出 0~5 个初始境界，每项含 id、name、cost、summary、promptRule。先给 0 点起步，再按 3、8、15 点拉开差距；没有明确位阶可返回 []，不把位阶等同于无敌。
               - keepsakes: 4~6 个贴合本书体系的开局随身物，每项含 id, name, tier (common|treasured|relic), cost (凡物1~2、秘宝3~4、异宝5~7), description, promptRule。
               - exclusiveTraits: 3~5 个专为本书量身定制、带点抽象有趣或贴合本书风味梗的专属特质（含 1 个有趣短板 + 2~4 个正向特质），每项含 id, name, tier (flaw|common|fine|rare|legendary), cost (短板-3~-2、凡品1~2、良品3~4、珍品5~6、绝品8~9), category (填 "本书专属"), summary, promptRule。
               - worldBookDrafts: 4~8 条防剧透世界书条目（覆盖开篇可见的势力、地理、核心规则、力量常识、独特术语），严禁剧透后续反转与幕后真相！每项含 id, name, keywords (触发关键词数组), content (简洁实用的设定正文), spoilerGuard (填 true)。
            """
        let payload: [String: Any] = [
            "bookTitle": context.bookTitle,
            "localGenre": context.worldGenre.rawValue,
            "chapterTitles": context.chapterTitles,
            "openingProse": context.openingProse,
            "worldSnippets": context.worldSnippets
        ]
        let userContent = String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        let messages = [StoryModelMessage(role: "system", content: instruction), .init(role: "user", content: userContent)]
        let body = try JSONSerialization.data(withJSONObject: [
            "model": configuration.model,
            "stream": false,
            "messages": messages.map { ["role": $0.role, "content": $0.content] }
        ])
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return .init(messages: messages, configuration: configuration, body: body, fallback: fallback)
    }

    public static func deconstruct(_ draft: Draft) async throws -> StoryWorldDeconstructionResult {
        try await deconstruct(draft) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body) { _ in }
        }
    }

    public static func deconstructForUI(_ draft: Draft) async throws -> StoryWorldDeconstructionResult {
        try await deconstructStrict(draft) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body) { _ in }
        }
    }

    static func deconstruct(_ draft: Draft, completion: StoryCompletion) async throws -> StoryWorldDeconstructionResult {
        do { return try await deconstructStrict(draft, completion: completion) }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return draft.fallback }
    }

    private static func deconstructStrict(_ draft: Draft, completion: StoryCompletion) async throws -> StoryWorldDeconstructionResult {
        try Task.checkCancellation()
        let raw = try await completion(draft.configuration, draft.body)
        try Task.checkCancellation()
        let text = StoryThinkingExtractor.extract(from: raw).prose
        guard let sanitized = StoryModelJSONSanitizer.sanitizedContainer(from: text, open: "{", close: "}") else {
            throw StoryModelTransportError.malformed
        }
        var parsed = try JSONDecoder().decode(StoryWorldDeconstructionResult.self, from: Data(sanitized.utf8))
        if parsed.worldSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parsed.worldSummary = draft.fallback.worldSummary }
        if parsed.powerSystem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parsed.powerSystem = draft.fallback.powerSystem }
        if parsed.ageSuggestions.isEmpty { parsed.ageSuggestions = draft.fallback.ageSuggestions }
        if parsed.races.isEmpty { parsed.races = draft.fallback.races }
        if parsed.origins.isEmpty { parsed.origins = draft.fallback.origins }
        parsed.keepsakes = parsed.keepsakes.prefix(8).enumerated().map { idx, item in
            let range: ClosedRange<Int> = item.tier == .common ? 1...2 : (item.tier == .treasured ? 3...4 : 5...7)
            let clamped = min(range.upperBound, max(range.lowerBound, item.cost))
            let cleanID = item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "decon_ks_\(idx)" : item.id
            return .init(id: cleanID, name: item.name, tier: item.tier, cost: clamped, description: item.description, promptRule: item.promptRule)
        }
        var realmIDs = Set<String>()
        parsed.realmOptions = Array(parsed.realmOptions.filter { item in
            [0, 3, 8, 15].contains(item.cost) && !item.name.isEmpty && !item.id.isEmpty && realmIDs.insert(item.id).inserted
        }.prefix(5))
        if parsed.keepsakes.isEmpty { parsed.keepsakes = draft.fallback.keepsakes }
        var traitIDs = Set<String>()
        parsed.exclusiveTraits = Array(parsed.exclusiveTraits.enumerated().compactMap { idx, trait -> StoryCharacterTrait? in
            let cleanName = trait.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanSummary = trait.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty, !cleanSummary.isEmpty else { return nil }
            let cleanID = trait.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "decon_tr_\(idx)" : trait.id
            guard traitIDs.insert(cleanID).inserted else { return nil }
            let cleanRule = trait.promptRule.trimmingCharacters(in: .whitespacesAndNewlines)
            return StoryCharacterTrait(
                id: cleanID,
                name: cleanName,
                tier: trait.tier,
                cost: trait.cost,
                category: "本书专属",
                summary: cleanSummary,
                promptRule: cleanRule.isEmpty ? cleanSummary : cleanRule
            )
        }.prefix(8))
        var wbNames = Set<String>()
        parsed.worldBookDrafts = Array(parsed.worldBookDrafts.enumerated().compactMap { idx, item -> StoryWorldDeconstructionResult.WorldBookDraft? in
            let cleanContent = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanContent.isEmpty else { return nil }
            let cleanName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let dedupKey = cleanName.isEmpty ? cleanContent : cleanName
            guard wbNames.insert(dedupKey).inserted else { return nil }
            let cleanID = item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "decon_wb_\(idx)" : item.id
            return .init(id: cleanID, name: cleanName, keywords: item.keywords, content: cleanContent, spoilerGuard: item.spoilerGuard)
        }.prefix(12))
        if parsed.worldBookDrafts.isEmpty {
            parsed.worldBookDrafts = draft.fallback.worldBookDrafts
        }
        return parsed
    }
}

extension LibraryService {
    /// Three-layer deconstruction input: up to 28 chapter titles, up to ~18KB opening prose, and world-setting snippets.
    public func storyWorldDeconstructionContext(for requested: LibraryBook) async throws -> StoryWorldDeconstructionContext {
        try Task.checkCancellation()
        guard let book = try await store.book(id: requested.id), book.versionID == requested.versionID,
              book.format == requested.format, book.addedAt == requested.addedAt else { throw LibraryError.missingBook }
        let titles: [String]
        let prose: String
        let byteCap = 18 * 1024
        switch book.format {
        case .epub:
            let url = try await store.epubFileURL(bookID: book.id)
            guard try EPUBResourceStore.sourceDigest(url) == book.id else { throw LibraryError.changedFile }
            let snapshot = try await store.storedEPUBSnapshot(bookID: book.id)
            guard snapshot.package.versionID == book.versionID else { throw LibraryError.changedFile }
            let allNavTitles = snapshot.package.navigation.map(\.title).filter { !$0.isEmpty }
            titles = StoryWorldDeconstructor.sampleChapterTitles(allNavTitles, maxCount: 28)
            var collected = ""
            for path in snapshot.package.spine.prefix(8) {
                try Task.checkCancellation()
                for node in (try snapshot.package.nodes(at: path) ?? []) {
                    let part = node.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !part.isEmpty, part != "图片页", part != "空白页" else { continue }
                    if collected.utf8.count + part.utf8.count > byteCap { break }
                    if !collected.isEmpty { collected.append("\n") }
                    collected += part
                }
                if collected.utf8.count >= byteCap { break }
            }
            prose = collected.isEmpty ? try StoryOpeningText.from(package: snapshot.package) : collected
        case .txt:
            guard let encoding = book.encoding else { throw LibraryError.invalidEncoding }
            let url = try await store.fileURL(bookID: book.id)
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let prefix = try file.read(upToCount: 64 * 1024) ?? Data()
            let decoder = TXTProcessor()
            var decodedText = ""
            let trimLimit = book.byteCount > prefix.count ? 3 : 0
            for trim in 0...trimLimit {
                if let doc = try? await decoder.decode(Data(prefix.dropLast(trim)), using: encoding) {
                    decodedText = doc.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
            guard !decodedText.isEmpty else { throw StoryLaunchError.missingOpening }
            prose = String(decodedText.prefix(6000))
            if book.byteCount > prefix.count {
                do {
                    let index = try await openDerivedBook(id: book.id, budget: ReaderStoragePolicy.budget(), rebuildIfNeeded: true)
                    do {
                        let totalChapters = index.metadata.chapterCount
                        if totalChapters <= 28 {
                            titles = try await index.chapters(start: 0, limit: 28).compactMap(\.title)
                        } else {
                            let headCount = 12
                            let tailBudget = 16
                            var sampled = try await index.chapters(start: 0, limit: headCount).compactMap(\.title)
                            let restCount = totalChapters - headCount
                            var seenIdx = Set<Int>()
                            for step in 0..<tailBudget {
                                let offset = Int(round(Double(step) * Double(restCount - 1) / Double(tailBudget - 1)))
                                let chapterIdx = headCount + offset
                                guard seenIdx.insert(chapterIdx).inserted else { continue }
                                if let title = try await index.chapters(start: chapterIdx, limit: 1).first?.title {
                                    sampled.append(title)
                                }
                            }
                            titles = sampled
                        }
                        await index.close()
                    } catch { await index.close(); throw error }
                } catch DerivedStorageError.budgetExceeded {
                    titles = []
                }
            } else {
                let doc = try await decoder.decode(prefix, using: encoding)
                titles = StoryWorldDeconstructor.sampleChapterTitles((try await decoder.chapters(in: doc)).compactMap(\.title), maxCount: 28)
            }
        }
        let snippets = try await localBookSnippets(for: StoryWorldDeconstructor.keywords, book: book, maxSnippets: 18)
        let genre = StoryImmersiveOpeningGenerator.inferWorldGenre(bookTitle: book.title, excerpt: prose, chapterTitles: titles)
        return .init(bookTitle: book.title, chapterTitles: titles, openingProse: prose, worldSnippets: snippets, worldGenre: genre)
    }
}

public enum StoryWorldDeconstructionCache {
    private static let key = "story.worldDeconstructionCache.v1"
    private static let maxEntries = 24
    private static let lock = NSLock()

    private struct Entry: Codable {
        let bookID: String
        let result: StoryWorldDeconstructionResult
    }

    public static func load(bookID: UUID, defaults: UserDefaults = .standard) -> StoryWorldDeconstructionResult? {
        load(bookID: bookID.uuidString, defaults: defaults)
    }

    public static func save(_ result: StoryWorldDeconstructionResult, bookID: UUID, defaults: UserDefaults = .standard) {
        save(result, bookID: bookID.uuidString, defaults: defaults)
    }

    public static func clear(bookID: UUID, defaults: UserDefaults = .standard) {
        clear(bookID: bookID.uuidString, defaults: defaults)
    }

    private static func readAll(defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    public static func load(bookID: String, defaults: UserDefaults = .standard) -> StoryWorldDeconstructionResult? {
        lock.withLock {
            readAll(defaults: defaults).first { $0.bookID == bookID }?.result
        }
    }

    public static func save(_ result: StoryWorldDeconstructionResult, bookID: String, defaults: UserDefaults = .standard) {
        lock.withLock {
            var entries = readAll(defaults: defaults)
            entries.removeAll { $0.bookID == bookID }
            entries.insert(.init(bookID: bookID, result: result), at: 0)
            if entries.count > maxEntries { entries.removeSubrange(maxEntries...) }
            if let data = try? JSONEncoder().encode(entries) {
                defaults.set(data, forKey: key)
            }
        }
    }

    public static func clear(bookID: String, defaults: UserDefaults = .standard) {
        lock.withLock {
            var entries = readAll(defaults: defaults)
            entries.removeAll { $0.bookID == bookID }
            if entries.isEmpty {
                defaults.removeObject(forKey: key)
            } else if let data = try? JSONEncoder().encode(entries) {
                defaults.set(data, forKey: key)
            }
        }
    }
}
