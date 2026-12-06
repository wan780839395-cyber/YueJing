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

/// Preview first. Generating a prologue never appends a turn or changes the frozen book excerpt.
public enum StoryImmersiveOpeningGenerator {
    public struct Draft: Sendable {
        public let messages: [StoryModelMessage]
        public let configuration: StoryModelConfiguration
        let body: Data
    }

    public struct Question: Codable, Equatable, Sendable {
        public let question: String
        public let placeholder: String
        public let suggestions: [String]
    }

    public static let offlineQuestions: [Question] = [
        .init(question: "你想以怎样的身份进入眼前的场景？", placeholder: "写下此刻的身份", suggestions: ["路过的人", "在此等候的人"]),
        .init(question: "入场时，什么最先吸引你的注意？", placeholder: "一个声音、动作或细节", suggestions: ["附近的动静", "自己的随身物件"]),
        .init(question: "面对陌生的局面，你会先怎样回应？", placeholder: "描述你的习惯", suggestions: ["先观察", "主动搭话"])
    ]

    public static func prepareQuestionsDraft(book: LibraryBook, excerpt: String, chapterTitles: [String], roleKind: StoryRoleKind,
                                             roleName: String, configuration: StoryModelConfiguration) throws -> Draft {
        let digest = StoryBookContextDigest(chapterTitles: chapterTitles, excerpt: excerpt.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !digest.excerpt.isEmpty else { throw StoryLaunchError.missingOpening }
        let instruction = "根据开篇与玩家角色提出 3–4 个可在当下回答的沉浸式问题。目录只辅助理解背景；不要引用后续章名、透露或暗示未来情节，也不要使用对原书后文的既有知识。问题、占位文字和建议都不能剧透。不替玩家决定。仅返回 JSON 数组：[{\"question\":\"…\",\"placeholder\":\"…\",\"suggestions\":[\"…\"]}]。"
        let context = "书名：\(book.title)\n目录锚点：\(digest.chapterTitles.joined(separator: "、"))\n原著开篇：\n\(digest.excerpt)\n玩家角色：\(roleKind == .canon ? "原著角色" : "原创角色") \(roleName)"
        let messages = [StoryModelMessage(role: "system", content: instruction), StoryModelMessage(role: "user", content: context)]
        let body = try JSONSerialization.data(withJSONObject: ["model": configuration.model, "stream": configuration.runtime.streamEnabled,
            "messages": messages.map { ["role": $0.role, "content": $0.content] }])
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return Draft(messages: messages, configuration: configuration, body: body)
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
            var json = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if json.hasPrefix("```"), json.hasSuffix("```"), let newline = json.firstIndex(of: "\n") {
                json = String(json[json.index(after: newline)...].dropLast(3))
            }
            let questions = try JSONDecoder().decode([Question].self, from: Data(json.utf8))
            let valid = questions.filter { !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.placeholder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return valid.count >= 3 ? Array(valid.prefix(4)) : offlineQuestions
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return offlineQuestions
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
