import CryptoKit
import Foundation
import NaturalLanguage
import TXTCore

struct StoryBookSnippet: Sendable {
    let text: String
    let spoilerGuard: Bool
}

extension LibraryService {
    /// No reading lease or progress writes. Read from the managed catalog, not the Files URL.
    public func storyOpening(for requested: LibraryBook) async throws -> String {
        try await openingContext(for: requested, includeTitles: false).excerpt
    }

    public func storyBookContextDigest(for requested: LibraryBook) async throws -> StoryBookContextDigest {
        try await openingContext(for: requested, includeTitles: true)
    }

    private func openingContext(for requested: LibraryBook, includeTitles: Bool) async throws -> StoryBookContextDigest {
        try Task.checkCancellation()
        guard let book = try await store.book(id: requested.id), book.versionID == requested.versionID,
              book.format == requested.format, book.addedAt == requested.addedAt else { throw LibraryError.missingBook }
        switch book.format {
        case .epub:
            let url = try await store.epubFileURL(bookID: book.id)
            guard try EPUBResourceStore.sourceDigest(url) == book.id else { throw LibraryError.changedFile }
            let snapshot = try await store.storedEPUBSnapshot(bookID: book.id)
            guard snapshot.package.versionID == book.versionID else { throw LibraryError.changedFile }
            let titles = includeTitles ? snapshot.package.navigation.map(\.title) : []
            return .init(chapterTitles: titles, excerpt: try StoryOpeningText.from(package: snapshot.package))
        case .txt:
            guard let encoding = book.encoding else { throw LibraryError.invalidEncoding }
            let url = try await store.fileURL(bookID: book.id)
            let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == book.byteCount else {
                throw LibraryError.changedFile
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var digest = SHA256(), prefix = Data(), count = 0
            let limit = 64 * 1024
            while let chunk = try file.read(upToCount: limit), !chunk.isEmpty {
                try Task.checkCancellation()
                guard chunk.count <= book.byteCount - count else { throw LibraryError.changedFile }
                count += chunk.count
                digest.update(data: chunk)
                prefix.append(contentsOf: chunk.prefix(limit - prefix.count))
            }
            guard count == book.byteCount, digest.finalize().map({ String(format: "%02x", $0) }).joined() == book.id else {
                throw LibraryError.changedFile
            }
            let decoder = TXTProcessor()
            // A verified file may be cut inside a 2–4 byte scalar. Only trim an artificial trailing boundary.
            let trimLimit = count > prefix.count ? 3 : 0
            for trim in 0...trimLimit {
                try Task.checkCancellation()
                do {
                    let document = try await decoder.decode(Data(prefix.dropLast(trim)), using: encoding)
                    let text = document.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        let excerpt = StoryOpeningText.from(text: text)
                        guard includeTitles else { return .init(chapterTitles: [], excerpt: excerpt) }
                        if count > prefix.count {
                            // The next chapter can be well beyond the excerpt. Page the real local TOC,
                            // without starting a reading session or including its chapter bodies.
                            do {
                                let index = try await openDerivedBook(id: book.id, budget: ReaderStoragePolicy.budget(), rebuildIfNeeded: true)
                                do {
                                    let chapters = try await index.chapters(start: 0, limit: StoryBookContextDigest.previewChapters + 1)
                                    await index.close()
                                    return .init(chapterTitles: chapters.compactMap(\.title), excerpt: excerpt)
                                } catch { await index.close(); throw error }
                            } catch DerivedStorageError.budgetExceeded { /* The verified opening is still usable. */ }
                        }
                        let titles = try await decoder.chapters(in: document).compactMap(\.title)
                        return .init(chapterTitles: titles, excerpt: excerpt)
                    }
                    break
                } catch TXTError.malformedInput(_, let offset) where trim < trimLimit && offset.value >= prefix.count - trim - 4 {
                    continue
                }
            }
        }
        throw StoryLaunchError.missingOpening
    }

    /// Search the managed version without opening a reading session or touching progress.
    func storyBookSnippets(for session: StorySession, keywords: [String]) async throws -> [StoryBookSnippet] {
        guard !keywords.isEmpty, let book = try await store.book(id: session.bookID),
              book.versionID == session.versionID else { return [] }
        return try await scanBookSnippets(for: keywords, book: book, maxSnippets: 3, opening: session.opening)
    }

    func localBookSnippets(for keywords: [String], book: LibraryBook, maxSnippets: Int? = nil) async throws -> [String] {
        try await scanBookSnippets(for: keywords, book: book, maxSnippets: maxSnippets, opening: nil).map(\.text)
    }

    private func scanBookSnippets(for keywords: [String], book: LibraryBook, maxSnippets: Int?, opening: String?) async throws -> [StoryBookSnippet] {
        guard !keywords.isEmpty else { return [] }
        guard let current = try await store.book(id: book.id), current.versionID == book.versionID,
              current.format == book.format, current.addedAt == book.addedAt else { throw LibraryError.missingBook }
        var snippets: [StoryBookSnippet] = [], seen = Set<String>()
        func collect(_ text: String, guarded: Bool) {
            for hit in StoryBookFactExtractor.extractSnippets(for: keywords, from: text, maxSnippets: maxSnippets) where seen.insert(hit).inserted {
                snippets.append(.init(text: hit, spoilerGuard: guarded))
                if snippets.count == maxSnippets { break }
            }
        }
        switch book.format {
        case .epub:
            let url = try await store.epubFileURL(bookID: book.id)
            guard try EPUBResourceStore.sourceDigest(url) == book.id else { throw LibraryError.changedFile }
            let snapshot = try await store.storedEPUBSnapshot(bookID: book.id)
            guard snapshot.package.versionID == book.versionID else { throw LibraryError.changedFile }
            let currentChapter = opening == nil ? 0 : try await store.storyReadingSpineIndex(in: snapshot.package)
            for (index, path) in snapshot.package.spine.enumerated() {
                try Task.checkCancellation()
                if let nodes = try snapshot.package.nodes(at: path) { collect(nodes.joined(separator: "\n"), guarded: index > currentChapter) }
                if snippets.count == maxSnippets { break }
            }
        case .txt:
            let budget = try ReaderStoragePolicy.budget()
            let source = try await openDerivedBook(id: book.id, budget: budget, rebuildIfNeeded: true)
            do {
                let total = source.metadata.utf16Count
                var cursor = 0, partialLine = ""
                guard source.metadata.versionID == book.versionID else { throw LibraryError.changedFile }
                var readEnd = total
                if let opening {
                    let anchor = try await store.storyReadingAnchor(for: book)
                    let chapter: TXTChapter?
                    if let anchor, anchor.rawByteOffset >= source.metadata.bomByteCount {
                        let page = try await ReadingDirectory.locate(anchor: anchor, chapterCount: source.metadata.chapterCount,
                            byteCount: book.byteCount, load: { try await source.chapters(start: $0, limit: $1) })
                        chapter = page.currentIndex.map { page.chapters[$0 - page.start] }
                    } else {
                        chapter = try await source.chapters(start: 0, limit: 1).first
                    }
                    if let chapter, chapter.title != nil {
                        readEnd = chapter.utf16Range.end.value
                    } else {
                        // An unsectioned TXT is not one giant already-read chapter.
                        let raw = max(anchor?.rawByteOffset ?? 0, source.metadata.bomByteCount)
                        let offset = try await source.utf16Offset(for: RawByteOffset(raw)).value
                        readEnd = try await source.composedStart(at: min(total, max(opening.utf16.count, offset)))
                    }
                }
                while cursor < total {
                    try Task.checkCancellation()
                    let guarded = cursor >= readEnd
                    let segmentEnd = guarded ? total : readEnd
                    let end = try await source.composedStart(at: cursor + min(segmentEnd - cursor, budget.maximumReadUTF16))
                    guard end > cursor else { throw DerivedStorageError.budgetExceeded }
                    let range = try UTF16Range(location: UTF16Offset(cursor), length: end - cursor)
                    let text = try await source.text(in: range).text
                    // Preserve words and their excerpt context on either side of a read boundary.
                    if end == segmentEnd { collect(partialLine + text, guarded: guarded); partialLine = "" }
                    else if let newline = text.lastIndex(where: \.isNewline) {
                        collect(partialLine + text[..<newline], guarded: guarded)
                        partialLine = String(text[text.index(after: newline)...])
                    } else { partialLine += text }
                    if snippets.count == maxSnippets { break }
                    cursor = end
                }
                await source.close()
            } catch { await source.close(); throw error }
        }
        return snippets
    }
}

public enum StoryBookFactExtractor {
    private static let stopWords: Set<String> = [
        "我", "你", "他", "她", "它", "我们", "你们", "他们", "自己", "这个", "那个", "这里", "那里", "什么", "一个", "一些",
        "的", "了", "和", "在", "也", "然后", "于是", "因为", "所以", "但是", "如果", "已经", "还是", "没有", "可以", "看到", "看见",
        "a", "an", "the", "and", "or", "but", "at", "by", "for", "from", "in", "of", "on", "to", "with", "is", "are", "was", "were",
        "be", "been", "have", "has", "had", "i", "you", "he", "she", "it", "we", "they", "me", "my", "his", "her", "their", "this", "that", "then"
    ]

    public static func extractKeywords(from texts: [String], roleName: String) -> [String] {
        var keys: [String] = [], seen = Set<String>()
        func add(_ word: String) {
            let key = word.lowercased()
            guard word.contains(where: \.isLetter), !stopWords.contains(key), seen.insert(key).inserted else { return }
            keys.append(word)
        }
        let tokenizer = NLTokenizer(unit: .word)
        for text in texts {
            tokenizer.string = text
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let word = text[range]
                if word.count > 1 { add(String(word)) }
                return true
            }
        }
        // Keep the explicit player name intact, even for single-character or multiword names.
        add(roleName.trimmingCharacters(in: .whitespacesAndNewlines))
        return keys
    }

    /// Local excerpts in keyword priority order, then occurrence order. The context window never clips the match.
    public static func extractSnippets(for keywords: [String], from bookText: String, maxSnippets: Int? = 5) -> [String] {
        if let maxSnippets, maxSnippets <= 0 { return [] }
        guard !bookText.isEmpty else { return [] }
        var searched = Set<String>(), seen = Set<String>(), snippets: [String] = []
        for raw in keywords {
            let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty, searched.insert(keyword).inserted else { continue }
            var start = bookText.startIndex
            while start < bookText.endIndex,
                  let hit = bookText.range(of: keyword, options: .caseInsensitive, range: start..<bookText.endIndex) {
                let before = bookText[..<hit.lowerBound].suffix(40)
                let after = bookText[hit.upperBound...].prefix(40)
                let left = before.lastIndex(where: \.isNewline).map { bookText.index(after: $0) } ?? before.startIndex
                let right = after.firstIndex(where: \.isNewline) ?? after.endIndex
                let excerpt = bookText[left..<right].trimmingCharacters(in: .whitespacesAndNewlines)
                if seen.insert(excerpt).inserted {
                    snippets.append(excerpt)
                    if snippets.count == maxSnippets { return snippets }
                }
                start = hit.upperBound
            }
        }
        return snippets
    }
}

public enum StoryWorldGenre: String, CaseIterable, Codable, Equatable, Sendable {
    case xianxia = "修仙玄幻", wuxiaHistorical = "古代武侠", urbanModern = "都市现代"
    case westernFantasy = "西幻魔法", scifiCyber = "科幻赛博", mysterySuspense = "悬疑推理", general = "通用叙事"

    fileprivate var keywords: [String] {
        switch self {
        case .xianxia:
            return [
                "修仙", "玄幻", "仙侠", "修真", "练气", "炼气", "筑基", "金丹", "元婴", "化神", "渡劫",
                "灵气", "宗门", "道友", "修士", "灵根", "丹药", "法宝", "飞剑", "洞府", "长老", "师尊",
                "仙门", "妖兽", "灵石", "神识", "阵法", "剑修", "丹田", "仙界", "炼丹", "御剑", "仙宗", "魔修"
            ]
        case .wuxiaHistorical:
            return [
                "古代", "武侠", "宫廷", "江湖", "侠客", "大侠", "内力", "朝堂", "王爷", "剑客",
                "镖局", "客栈", "官府", "轻功", "刀客", "酒肆", "衙门", "皇宫", "世家", "掌门", "武林", "朝廷"
            ]
        case .urbanModern:
            return ["都市", "现代", "职场", "校园", "公司", "手机", "地铁", "大学", "写字楼", "总裁", "公寓"]
        case .westernFantasy:
            return ["西幻", "魔法", "异界", "骑士", "精灵", "魔力", "王国", "公会", "法师", "龙骑士", "圣殿"]
        case .scifiCyber:
            return ["科幻", "星际", "赛博", "末世", "星舰", "机甲", "义体", "联邦", "异能", "丧尸"]
        case .mysterySuspense:
            return ["悬疑", "推理", "惊悚", "凶案", "侦探", "密室", "尸检", "刑警"]
        case .general:
            return []
        }
    }

    public static func fromLabel(_ raw: String?) -> StoryWorldGenre? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let exact = StoryWorldGenre.allCases.first(where: { $0.rawValue == trimmed }) {
            return exact
        }
        let lower = trimmed.lowercased()
        if lower.contains("修仙") || lower.contains("仙侠") || lower.contains("修真") || lower.contains("玄幻") || lower.contains("xianxia") || lower.contains("cultivation") {
            return .xianxia
        }
        if lower.contains("武侠") || lower.contains("古代") || lower.contains("古风") || lower.contains("历史") || lower.contains("宫廷") || lower.contains("wuxia") {
            return .wuxiaHistorical
        }
        if lower.contains("都市") || lower.contains("现代") || lower.contains("校园") || lower.contains("职场") || lower.contains("modern") || lower.contains("urban") {
            return .urbanModern
        }
        if lower.contains("西幻") || lower.contains("西方奇幻") || lower.contains("魔法") || lower.contains("魔幻") || lower.contains("western fantasy") {
            return .westernFantasy
        }
        if lower.contains("科幻") || lower.contains("赛博") || lower.contains("星际") || lower.contains("末世") || lower.contains("sci-fi") || lower.contains("cyber") {
            return .scifiCyber
        }
        if lower.contains("悬疑") || lower.contains("推理") || lower.contains("刑侦") || lower.contains("惊悚") || lower.contains("mystery") {
            return .mysterySuspense
        }
        return nil
    }

    public static func resolve(
        profileGenre: String?,
        bookTitle: String,
        excerpt: String,
        premise: String = "",
        chapterTitles: [String] = []
    ) -> StoryWorldGenre {
        if let explicit = fromLabel(profileGenre), explicit != .general {
            return explicit
        }
        let combinedExcerpt = premise.isEmpty ? excerpt : (excerpt + "\n" + premise)
        return StoryImmersiveOpeningGenerator.inferWorldGenre(
            bookTitle: bookTitle,
            excerpt: combinedExcerpt,
            chapterTitles: chapterTitles
        )
    }

    /// World-authentic visual cues appended to image generation prompts so Western-trained image
    /// models do not drift Chinese xianxia / wuxia / modern worlds into Latin/Western fantasy.
    public var imageWorldAnchorTokens: String {
        switch self {
        case .xianxia:
            return "Chinese xianxia cultivation world, East Asian Chinese facial features and black or dark hair unless specified, traditional Chinese Hanfu and Daoist cultivation robes, classical Chinese mountain architecture with upturned eaves and mist-shrouded peaks, ancient stone courtyards and Eastern jade talisman aesthetics, avoid Western medieval fantasy, avoid European castle, avoid Latin or Caucasian facial features unless specified"
        case .wuxiaHistorical:
            return "Chinese historical wuxia world, East Asian Chinese facial features and dark hair unless specified, traditional Chinese ancient attire and martial robes, classical Chinese timber architecture, tiled roofs, lanterns and bamboo landscapes, avoid Western medieval fantasy, avoid European architecture"
        case .urbanModern:
            return "contemporary East Asian urban setting, East Asian Chinese facial features unless specified, modern everyday clothing, realistic contemporary city architecture and interiors, avoid medieval fantasy"
        case .westernFantasy:
            return "Western high fantasy setting, European medieval-inspired architecture and attire, arcane magical atmosphere"
        case .scifiCyber:
            return "futuristic sci-fi setting, advanced technology environment, sleek futuristic architecture and gear"
        case .mysterySuspense:
            return "grounded realistic mystery suspense setting, atmospheric lighting, authentic interiors matching the story era"
        case .general:
            return ""
        }
    }

    /// Concise guidance injected into text generation prompts solely for crafting `[img: ...]` tags.
    public var imageWritingGuidance: String {
        switch self {
        case .xianxia:
            return "当前作品为中式修仙玄幻世界观。编写 [img: ...] 画面描述时，人物默认明确写出东亚/中式面孔特征（如 East Asian features、乌发束髻/玉簪等，除非剧情另有异族设定），服饰采用中式汉服/道袍/广袖等制式，背景采用中式飞檐亭阁、灵山云海、青石庭院、竹林丹房等东方仙侠风貌；切勿使用易触发西幻或拉丁裔/欧美外观的泛词（如 Western fantasy、medieval castle、wizard、elf）。"
        case .wuxiaHistorical:
            return "当前作品为中式古代武侠/历史世界观。编写 [img: ...] 画面描述时，人物默认明确写出东亚/中式面孔与古代发式，服饰采用中式古装/劲装/长衫，背景采用中式木构阁楼、青瓦客栈、竹林石街等传统建筑；避免西方中世纪或奇幻元素。"
        case .urbanModern:
            return "当前作品为现代都市世界观。编写 [img: ...] 画面描述时，人物默认东亚现代面孔与日常现代着装，背景贴合真实当代城市与室内环境；避免古代或奇幻元素。"
        case .westernFantasy:
            return "当前作品为西方奇幻世界观。编写 [img: ...] 画面描述时，人物种族、服饰与魔法建筑贴合西幻设定。"
        case .scifiCyber:
            return "当前作品为科幻/赛博世界观。编写 [img: ...] 画面描述时，服饰、装备与环境建筑贴合未来科技与科幻氛围。"
        case .mysterySuspense:
            return "当前作品为悬疑推理世界观。编写 [img: ...] 画面描述时，保持写实克制的人物与时代环境细节，注重光影氛围。"
        case .general:
            return ""
        }
    }
}

/// Preview first. Generating a prologue never appends a turn or changes the frozen book excerpt.
public enum StoryImmersiveOpeningGenerator {
    public struct Draft: Sendable {
        public let messages: [StoryModelMessage]
        public let configuration: StoryModelConfiguration
        let body: Data
        fileprivate(set) var fallbackQuestions: [Question] = StoryImmersiveOpeningGenerator.offlineQuestions
    }

    public struct Question: Codable, Equatable, Sendable {
        public let question: String
        public let placeholder: String
        public let suggestions: [String]
        public let dimension: String?

        // Synthesized Decodable uses decodeIfPresent for the optional dimension.
        public init(question: String, placeholder: String, suggestions: [String], dimension: String? = nil) {
            self.question = question; self.placeholder = placeholder; self.suggestions = suggestions; self.dimension = dimension
        }
    }

    public static let offlineQuestions: [Question] = [
        .init(question: "你想以怎样的身份进入眼前的场景？", placeholder: "写下此刻的身份", suggestions: ["路过的人", "在此等候的人"]),
        .init(question: "入场时，什么最先吸引你的注意？", placeholder: "一个声音、动作或细节", suggestions: ["附近的动静", "自己的随身物件"]),
        .init(question: "面对陌生的局面，你会先怎样回应？", placeholder: "描述你的习惯", suggestions: ["先观察", "主动搭话"])
    ]

    public static func inferWorldGenre(bookTitle: String, excerpt: String, chapterTitles: [String]) -> StoryWorldGenre {
        let titles = chapterTitles.joined(separator: "\n")
        var best = StoryWorldGenre.general, bestScore = 0
        for genre in StoryWorldGenre.allCases {
            let score = genre.keywords.reduce(0) { sum, word in
                sum + (bookTitle.contains(word) ? 3 : 0) + titles.components(separatedBy: word).count - 1
                    + excerpt.components(separatedBy: word).count - 1
            }
            if score > bestScore { best = genre; bestScore = score }
        }
        return best
    }

    public static func adaptiveOfflineQuestions(for genre: StoryWorldGenre, roleKind: StoryRoleKind, roleName: String) -> [Question] {
        let lead = roleKind == .canon ? "按开篇线索确认\(roleName)此刻的设定：" : "为融入这个世界的\(roleName)设定："
        func ask(_ dimension: String, _ text: String, _ hints: [String]) -> Question {
            Question(question: lead + text, placeholder: "写下\(dimension)，未确定的部分可留白", suggestions: hints, dimension: dimension)
        }
        let core = [ask("性别与年龄", "性别与年龄如何？", ["沿用开篇交代", "年龄尚不明确"]),
                    ask("核心性格与说话基调", "什么性格底色最能从一句话里听出来？", ["沉静，常用短句", "直爽，喜欢反问"]),
                    ask("特质与底线", "遇事通常先做什么？哪条底线绝不逾越？", ["先查证，不轻许诺", "先护人，不弃同伴"])]
        switch genre {
        case .xianxia: return core + [ask("境界与功法", "修为境界如何，灵根或功法有何特点？", ["初入练气", "功法未明"]), ask("种族与宗门", "出身哪个种族或宗门？", ["人族散修", "宗门弟子"])]
        case .wuxiaHistorical: return core + [ask("武学与门第", "武学境界、门派或爵位如何？", ["门派新秀", "无门无派"]), ask("处世信条", "立足江湖或朝堂靠什么信条？", ["重诺守义", "明哲保身"])]
        case .urbanModern: return core + [ask("职业与社会背景", "平日从事什么职业，有怎样的生活背景？", ["刚入职的新人", "在校学生"]), ask("生活圈与人际态度", "常与谁来往，相处时是什么态度？", ["同事间保持分寸", "对老友无话不谈"])]
        case .westernFantasy: return core + [ask("种族与职阶", "属于什么种族，职业或阶位如何？", ["人类骑士", "精灵学徒"]), ask("魔力与天赋", "怎样的魔力或天赋影响日常？", ["感知元素", "没有魔力"])]
        case .scifiCyber: return core + [ask("阵营与能力", "属于哪个阵营，有何改造或异能等级？", ["无阵营，无改造", "联邦义体技师"]), ask("专长与装备", "依赖哪项专长或随身装备？", ["维修终端", "野外急救包"])]
        case .mysterySuspense: return core + [ask("职业与观察习惯", "职业专长如何影响观察习惯？", ["先核对时间线", "留意证词矛盾"]), ask("弱点与底线", "哪种弱点易扰乱判断，仍要守住什么底线？", ["容易轻信熟人", "不凭直觉定罪"])]
        case .general: return core + [ask("身份背景", "来自哪里，以何身份出现？", ["当地居民", "外来访客"]), ask("入场动机", "眼下为何来到这里？", ["赴约", "寻找失物"])]
        }
    }

    public static func prepareQuestionsDraft(book: LibraryBook, excerpt: String, chapterTitles: [String], roleKind: StoryRoleKind,
                                             roleName: String, configuration: StoryModelConfiguration) throws -> Draft {
        let digest = StoryBookContextDigest(chapterTitles: chapterTitles, excerpt: excerpt.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !digest.excerpt.isEmpty else { throw StoryLaunchError.missingOpening }
        let genre = inferWorldGenre(bookTitle: book.title, excerpt: digest.excerpt, chapterTitles: digest.chapterTitles)
        let questions = adaptiveOfflineQuestions(for: genre, roleKind: roleKind, roleName: roleName)
        let dimensions = questions.compactMap(\.dimension).joined(separator: "、")
        let instruction = """
            【按世界观定制的防 OOC 角色问答要求】本地题材判断：\(genre.rawValue)。根据开篇提出 4–6 个此刻能回答的问题。
            \(roleKind == .canon ? "请玩家确认原著角色此刻的状态、性格与说话风格，防止 OOC。" : "帮助玩家塑造贴合原著世界观的新角色。")
            参考维度：\(dimensions)。覆盖性别、年龄、核心性格、鲜明特质与行为底线；按实际世界观增删问题。
            修仙、武侠按背景询问境界、宗门或门派；西幻可问种族、职阶。都市、现代及悬疑不问修仙境界或奇幻种族，改问职业、人际与生活背景。
            目录只辅助理解背景；不引用后续章名，不使用后文知识，不透露或暗示未来情节，不替玩家决定。占位文字和建议同样不得剧透。
            仅返回 JSON 数组；每题含 dimension（维度短标签）、question、placeholder 字符串和 suggestions（2–4 个符合作品调性的字符串）。
            """
        let context = "书名：\(book.title)\n目录锚点：\(digest.chapterTitles.joined(separator: "、"))\n原著开篇：\n\(digest.excerpt)\n玩家角色：\(roleKind == .canon ? "原著角色" : "原创角色") \(roleName)"
        let messages = [StoryModelMessage(role: "system", content: instruction), StoryModelMessage(role: "user", content: context)]
        let body = try JSONSerialization.data(withJSONObject: ["model": configuration.model, "stream": configuration.runtime.streamEnabled,
            "messages": messages.map { ["role": $0.role, "content": $0.content] }])
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        // No recognizable genre: retain the legacy context-neutral fallback.
        return Draft(messages: messages, configuration: configuration, body: body,
                     fallbackQuestions: genre == .general ? offlineQuestions : questions)
    }

    public static func generateQuestions(_ draft: Draft) async throws -> [Question] {
        try await generateQuestions(draft) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body) { _ in }
        }
    }

    static func generateQuestions(_ draft: Draft, completion: StoryCompletion) async throws -> [Question] {
        try Task.checkCancellation()
        do {
            let raw = try await completion(draft.configuration, draft.body)
            try Task.checkCancellation()
            var json = raw.replacingOccurrences(of: #"(?is)<(thought|thinking)>.*?</\1>"#, with: "", options: .regularExpression)
            // Prefer the fenced array: explanatory prose on either side can contain brackets too.
            if let fence = json.range(of: #"(?is)```(?:json)?\s*\[.*?\]\s*```"#, options: .regularExpression) {
                json = String(json[fence])
            }
            guard let first = json.firstIndex(of: "["), let last = json.lastIndex(of: "]"), first < last else {
                return draft.fallbackQuestions
            }
            let questions = try JSONDecoder().decode([Question].self, from: Data(json[first...last].utf8))
            let valid = questions.filter { !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.placeholder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return valid.count >= 3 ? Array(valid.prefix(6)) : draft.fallbackQuestions
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return draft.fallbackQuestions
        }
    }

    /// Prepare a preview in the launch wizard, before creating a durable session.
    public static func prepareOpeningDraft(book: LibraryBook, excerpt: String, roleKind: StoryRoleKind, roleName: String,
                                           premise: String, profile: StoryCharacterProfile?, configuration: StoryModelConfiguration,
                                           preset: StoryPresetVersion? = nil) throws -> Draft {
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryLaunchError.missingOpening }
        let seed = StorySession(id: UUID(), bookID: book.id, versionID: book.versionID, bookTitle: book.title, roleKind: roleKind,
                                roleName: roleName, premise: premise, opening: excerpt, presetID: preset?.summary.id,
                                createdAt: Date(), profile: profile)
        return try prepareOpeningDraft(session: seed, configuration: configuration, preset: preset)
    }

    public static func prepareOpeningDraft(session: StorySession, configuration: StoryModelConfiguration,
                                           preset: StoryPresetVersion? = nil) throws -> Draft {
        let prompt = "根据原著开篇与角色档案写本分支序幕，以可立即回应的入场钩子收尾。不替玩家决定行动。\n"
            + (session.profile?.promptText ?? session.premise)
        var seed = session
        seed.customOpening = nil
        let draft = try StoryGenerationBuilder.prepare(session: seed, turns: [], preset: preset, action: prompt,
                                                       configuration: configuration, includeTurnSidecars: false)
        return Draft(messages: draft.messages, configuration: configuration, body: draft.body)
    }

    public static func generateOpening(_ draft: Draft, onPartial: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> String {
        try await generateOpening(draft) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body, onPartial: onPartial)
        }
    }

    static func generateOpening(_ draft: Draft, completion: StoryCompletion) async throws -> String {
        let raw = try await completion(draft.configuration, draft.body)
        try Task.checkCancellation()
        let text = StoryMemoryProtocol.sections(raw).narration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoryGenerationError.incomplete }
        return text
    }

    public static func composeOfflineOpening(session: StorySession) -> String {
        composeOfflineOpening(excerpt: session.opening, roleName: session.roleName, premise: session.premise, profile: session.profile)
    }

    public static func composeOfflineOpening(excerpt: String, roleName: String, premise: String, profile: StoryCharacterProfile?) -> String {
        let lines = ["书页翻开：\n「\(excerpt)」", "此刻走进故事的是\(roleName)。",
                     profile?.identity ?? premise, profile?.background ?? "", profile?.personality ?? "", profile?.entryHook ?? ""]
        return lines.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n\n故事停在了你的第一步。你准备如何入场？"
    }
}
