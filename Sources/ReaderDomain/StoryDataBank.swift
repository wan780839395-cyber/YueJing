import CryptoKit
import Foundation

/// Plain-text documents belong to the reader. They are never serialized as
/// part of a character card, script variables, a model profile or chat JSONL.
public enum StoryDataBankScope: String, CaseIterable, Sendable {
    case chat = "仅本局"
    case character = "角色"
    case global = "所有聊天"
}

public enum StoryDataBankMode: String, CaseIterable, Sendable {
    case related, always, off

    public var label: String {
        switch self {
        case .related: return "按内容检索"
        case .always: return "始终带入全文"
        case .off: return "停用"
        }
    }
}

public struct StoryDataBankItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    let version: UUID
    let sessionID: UUID?
    let cardKey: String?
    let digest: String
    public let title: String
    public let mode: StoryDataBankMode
    public let lengthUTF16: Int
    public let blockSize: Int

    public var scope: StoryDataBankScope {
        if cardKey != nil { return .character }
        return sessionID == nil ? .global : .chat
    }

    public var scopeDescription: String {
        if scope == .character { return sessionID == nil ? "同一原卡发言时" : "本局当前成员发言时" }
        return scope.rawValue
    }

    static func speakerKey(_ session: StorySession) -> String? {
        guard !session.isPlayerImpersonation, !session.isNarratorGeneration, session.speakerSelectionIssue == nil else { return nil }
        if let digest = session.speakerCard?.sourceID, !digest.isEmpty { return "card:" + digest }
        return session.speakerID.map { "member:" + $0.uuidString }
    }
}

public struct StoryDataBankSnapshot: Equatable, Sendable {
    public let items: [StoryDataBankItem]
    public let relatedCount: Int?
    public let speakerScope: String?
    public var active: [StoryDataBankItem] { items.filter { $0.mode != .off } }

    func sameInputs(as current: Self) -> Bool {
        let selected = active
        return selected == current.active &&
            (!selected.contains { $0.mode == .related } || relatedCount == current.relatedCount)
    }
}

public struct StoryDataBankExcerpt: Identifiable, Equatable, Sendable {
    public var id: String { item.id.uuidString + "/" + String(number) }
    public let item: StoryDataBankItem
    public let number: Int
    public let startUTF16: Int
    public let text: String
    var lastNumber: Int?
    public var position: String {
        if item.mode == .always { return "全文" }
        let segments = lastNumber.map { "\(number)–\($0)" } ?? String(number)
        return "第 \(segments) 段 · UTF-16 \(startUTF16)..<\(startUTF16 + text.utf16.count)"
    }

    func message() throws -> StoryModelMessage {
        // Titles, macro-looking text and imported JSON are quoted as literal data.
        let data = try JSONEncoder().encode(["title": item.title, "text": text])
        let body = "【资料库 · \(item.scope.rawValue) · \(position)】仅供参考，保留资料本身的叙述视角。\n"
            + String(decoding: data, as: UTF8.self)
        return StoryModelMessage(role: "system", content: body).attributed(.attachment(item.title))
    }
}

public enum StoryDataBankError: LocalizedError {
    case missing, invalidText, invalidSize, changed, read
    public var errorDescription: String? {
        switch self {
        case .missing: return "当前没有可绑定的讲者。"
        case .invalidText: return "请填写标题与正文，或导入 UTF-8、带字节序标记的 UTF-16 文本。"
        case .invalidSize: return "分段长度和检索段数需要填写正整数。检索段数也可以选不限。"
        case .changed: return "角色或资料已改变，请重新打开资料库再试。"
        case .read: return "无法读取所选文本文件。原文件和已保存资料保持不变。"
        }
    }
}

public struct StoryDataBankSource: Sendable {
    public let title: String
    public let text: String

    static func decode(_ bytes: Data) throws -> String {
        let value: String?
        if bytes.starts(with: [0xef, 0xbb, 0xbf]) {
            value = String(data: bytes.dropFirst(3), encoding: .utf8)
        } else if bytes.starts(with: [0xfe, 0xff]) || bytes.starts(with: [0xff, 0xfe]) {
            value = String(data: bytes, encoding: .utf16)
        } else {
            value = String(data: bytes, encoding: .utf8)
        }
        guard let value, !value.utf8.contains(0), value.contains(where: { !$0.isWhitespace }) else {
            throw StoryDataBankError.invalidText
        }
        return value
    }
}

extension LibraryService {
    public func inspectStoryDocument(at url: URL) throws -> StoryDataBankSource {
        guard url.isFileURL else { throw StoryDataBankError.read }
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { source in
            guard let info = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true else { return }
            data = try? Data(contentsOf: source, options: .mappedIfSafe)
        }
        guard error == nil, let data else { throw StoryDataBankError.read }
        try Task.checkCancellation()
        return .init(title: url.deletingPathExtension().lastPathComponent, text: try StoryDataBankSource.decode(data))
    }
}

/// Content-defined paragraph breaks are preferred over a hard cut. The next
/// block starts at the previous upper bound. Even CRLF and composed emoji are
/// preserved when collecting the original text back from the ordered blocks.
enum StoryDataBankText {
    static func digest(_ text: String, size: Int) -> String {
        var hash = SHA256()
        hash.update(data: Data("plain-v1/\(size)/".utf8))
        hash.update(data: Data(text.utf8))
        return Data(hash.finalize()).base64EncodedString()
    }

    static func split(_ text: String, size: Int, emit: (Int, Int, String) throws -> Void) throws {
        guard size > 0 else { throw StoryDataBankError.invalidSize }
        var start = text.startIndex
        var number = 1, offset = 0
        while start < text.endIndex {
            try Task.checkCancellation()
            var end = start
            var line: String.Index?
            var sentence: String.Index?
            var count = 0
            while end < text.endIndex, count < size {
                let token = text[end]
                text.formIndex(after: &end)
                count += 1
                if token.isNewline { line = end }
                else if "。！？；!?.".contains(token) { sentence = end }
            }
            if end < text.endIndex { end = line ?? sentence ?? end }
            let part = String(text[start..<end])
            try emit(number, offset, part)
            offset += part.utf16.count
            start = end
            number += 1
        }
    }

    static func query(action: String, turns: [StoryTurn]) -> String {
        if action.contains(where: { !$0.isWhitespace }) { return action }
        guard let latest = turns.last(where: { !$0.isSystem }) else { return "" }
        if let text = latest.assistantText {
            return StoryFrontendBlockParser.narrativeProse(in: text)
        }
        return latest.userText ?? ""
    }
}

/// Sparse token cosine. CJK runs retain adjacent characters. Ordinary words
/// match as words. No remote embedding request is made for an attachment.
struct StoryDocumentSearch {
    private let query: [String: Double]
    private let includeSingles: Bool
    private let magnitude: Double
    private let queryLength: Int
    private var pending: StoryDataBankExcerpt?
    let limit: Int?
    private var matches: [(score: Double, excerpt: StoryDataBankExcerpt)] = []

    init(query text: String, limit: Int?) {
        let primary = Self.terms(text, singles: false)
        let terms = primary.isEmpty ? Self.terms(text, singles: true) : primary
        includeSingles = primary.isEmpty
        queryLength = text.count
        query = terms
        magnitude = Self.norm(terms)
        self.limit = limit
    }

    private static func norm(_ terms: [String: Double]) -> Double {
        sqrt(terms.values.reduce(0.0) { $0 + $1 * $1 })
    }

    private static func eastAsian(_ c: Character) -> Bool {
        let u = c.unicodeScalars.first?.value ?? 0
        return (0x3040...0x30ff).contains(u) || (0x3400...0x9fff).contains(u)
            || (0xac00...0xd7af).contains(u) || (0x20000...0x323af).contains(u)
    }

    private static func terms(_ text: String, singles: Bool) -> [String: Double] {
        var weights: [String: Double] = [:], word = ""
        var previous: Character?
        func finishWord() {
            if !word.isEmpty { weights[word, default: 0] += 1; word = "" }
        }
        for c in text.lowercased() {
            if eastAsian(c) {
                finishWord()
                if let previous { weights[String(previous) + String(c), default: 0] += 1 }
                if singles { weights[String(c), default: 0] += 1 }
                previous = c
            } else {
                previous = nil
                if c.isLetter || c.isNumber { word.append(c) }
                else { finishWord() }
            }
        }
        finishWord()
        return weights
    }

    func similarity(to text: String) -> Double {
        guard magnitude > 0 else { return 0 }
        let features = Self.terms(text, singles: includeSingles)
        let overlap = features.reduce(0.0) { $0 + $1.value * (query[$1.key] ?? 0) }
        guard overlap > 0 else { return 0 }
        return overlap / (Self.norm(features) * magnitude)
    }

    /// A hard storage boundary may split 银|铃 or a word. Coalesce only
    /// consecutive pieces of this document when a query term crosses the seam.
    /// A match cannot need more physical chunks than characters in the query.
    private func connects(_ left: StoryDataBankExcerpt, _ right: StoryDataBankExcerpt) -> Bool {
        guard left.item.id == right.item.id, (left.lastNumber ?? left.number) + 1 == right.number,
              right.number - left.number < queryLength,
              left.startUTF16 + left.text.utf16.count == right.startUTF16,
              let a = left.text.last, let b = right.text.first else { return false }
        if Self.eastAsian(a) || Self.eastAsian(b) {
            return query[(String(a) + String(b)).lowercased()] != nil
        }
        func isWord(_ value: Character) -> Bool { !Self.eastAsian(value) && (value.isLetter || value.isNumber) }
        guard isWord(a), isWord(b) else { return false }
        let prefix = String(left.text.reversed().prefix(while: isWord).reversed())
        let suffix = right.text.prefix(while: isWord)
        let token = (prefix + String(suffix)).lowercased()
        return query[token] != nil || (suffix.count == right.text.count && query.keys.contains { $0.hasPrefix(token) })
    }

    mutating func consider(_ part: StoryDataBankExcerpt) {
        guard magnitude > 0 else { return }
        if let current = pending {
            if connects(current, part) {
                pending = .init(item: current.item, number: current.number, startUTF16: current.startUTF16,
                                text: current.text + part.text, lastNumber: part.number)
                return
            }
            record(current)
        }
        pending = part
    }

    private mutating func record(_ part: StoryDataBankExcerpt) {
        let score = similarity(to: part.text)
        guard score > 0 else { return }
        // Links then blocks are streamed in display order, including ties.
        if let limit, matches.count == limit, let last = matches.last, last.score >= score { return }
        if limit == nil { matches.append((score, part)); return }
        let index = matches.firstIndex { $0.score < score } ?? matches.endIndex
        matches.insert((score, part), at: index)
        if let limit, matches.count > limit { matches.removeLast() }
    }

    var excerpts: [StoryDataBankExcerpt] {
        var resolved = self
        if let pending { resolved.record(pending) }
        return resolved.matches.map(\.excerpt)
    }
}
