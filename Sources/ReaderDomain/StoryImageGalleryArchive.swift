import CryptoKit
import Foundation
import os

/// Source identity is independent of style, transient model settings and the UUID of
/// a newly-forked copy. Only a digest of the narrative is kept in the image index.
public struct StoryIllustrationSource: Codable, Hashable, Sendable {
    public private(set) var sequence: Int
    public let turnID: UUID?
    public let contentDigest: String
    public private(set) var chapterTitle: String?
    /// Absent in old indexes. A new speaker may repeat the same words, including
    /// the very same image prompt, in an alternate reply at this position.
    public let speakerDigest: String?
    /// Restoring a swipe or forking a story allocates new turn IDs. Its
    /// candidate number, unlike the database ID, survives both operations.
    /// Older indexes do not have it and still need the original digest.
    public private(set) var candidate: Int?

    public init(turn: StoryTurn, chapterTitle: String? = nil) {
        let participants = [turn.speakerID?.uuidString, turn.speakerName, turn.playerName]
        let speaker = participants.contains(where: { $0 != nil })
            ? Self.digest(participants.map { $0 ?? "" }.joined(separator: "\u{0}")) : nil
        self.init(sequence: turn.sequence, turnID: turn.id, text: turn.narration,
                  chapterTitle: chapterTitle, speakerDigest: speaker)
        candidate = turn.envelope?.swipeIndex ?? 0
    }

    public init(opening: String, chapterTitle: String? = nil) {
        self.init(sequence: 0, turnID: nil, text: opening, chapterTitle: chapterTitle)
    }

    private init(sequence: Int, turnID: UUID?, text: String, chapterTitle: String?, speakerDigest: String? = nil) {
        self.sequence = sequence
        self.turnID = turnID
        self.contentDigest = Self.digest(text)
        self.speakerDigest = speakerDigest
        let line = text.drop(while: \.isNewline).prefix(while: { !$0.isNewline })
        self.chapterTitle = chapterTitle ?? Self.heading(String(line))
    }

    private static func heading(_ line: String) -> String? {
        let first = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty else { return nil }
        if first.lowercased().hasPrefix("chapter ") || first.hasPrefix("# ") { return first }
        guard first.hasPrefix("第"), !first.contains(where: { "。！？".contains($0) }) else { return nil }
        let ordinal = first.dropFirst().prefix { $0.isNumber || $0.isWhitespace || "零〇一二三四五六七八九十百千万亿两".contains($0) }
        guard !ordinal.isEmpty, let unit = first.dropFirst(1 + ordinal.count).first, "章节卷回".contains(unit) else { return nil }
        return first
    }

    /// A single reply can contain several chapters, or repeat an identical image prompt.
    /// Match each version to the heading immediately preceding its own prompt, in source order.
    public static func chapterTitles(for segments: [StoryImageSegment]) -> [Int: String] {
        var latest: String?, result: [Int: String] = [:]
        for (index, segment) in segments.enumerated() {
            switch segment {
            case .text(let prose):
                prose.enumerateLines { line, _ in
                    if let value = heading(line) { latest = value }
                }
            case .imagePrompt:
                result[index] = latest
            }
        }
        return result
    }

    public func atChapter(_ title: String?) -> Self {
        guard let title, sequence > 0 || chapterTitle == nil else { return self }
        var result = self
        result.chapterTitle = title
        return result
    }

    /// Only the local position changes. The original turn ID, text digest, chapter and
    /// prompt slot continue to identify the same revision of the reply.
    fileprivate func atSequence(_ number: Int) -> Self {
        var copy = self
        copy.sequence = number
        return copy
    }

    fileprivate func atCandidate(_ ordinal: Int?) -> Self {
        var copy = self
        copy.candidate = ordinal
        return copy
    }

    fileprivate var withoutTitle: Self {
        var copy = self
        copy.chapterTitle = nil
        return copy
    }

    /// A known candidate or speaker may never be silently substituted. An
    /// in-place edit can add a previously absent speaker to the same old row.
    func identifies(_ current: Self) -> Bool {
        let sameRow = turnID != nil && turnID == current.turnID
        if let candidate {
            guard candidate == current.candidate else { return false }
        } else if let currentIndex = current.candidate, currentIndex != 0, !sameRow {
            return false
        }
        return speakerDigest == current.speakerDigest || (speakerDigest == nil && sameRow)
    }

    static func digest(_ string: String) -> String {
        Data(SHA256.hash(data: Data(string.utf8))).base64EncodedString()
    }
}

public struct StoryIllustrationScene: Codable, Equatable, Sendable {
    public let source: StoryIllustrationSource?
    public let slot: String
    public let originalPrompt: String
    /// A zero-based position across rendered prose and panels, independent of the legacy slot key.
    public let imageIndex: Int?
    /// A unique prompt may be moved by a display regex. Repeated descriptions
    /// require a verified image ordinal or the exact original position.
    public let promptCount: Int?

    public init(source: StoryIllustrationSource?, slot: String, originalPrompt: String, imageIndex: Int? = nil,
                promptCount: Int? = nil) {
        self.source = source
        self.slot = slot
        self.originalPrompt = originalPrompt
        self.imageIndex = imageIndex
        self.promptCount = promptCount
    }

    public static func ordinals(for segments: [StoryImageSegment]) -> [Int: Int] {
        var results: [Int: Int] = [:]
        for (index, segment) in segments.enumerated() {
            if case .imagePrompt = segment { results[index] = results.count }
        }
        return results
    }

    public var key: String { key(at: slot) }

    /// Removing prose before the first tag can move a later image into the
    /// exact same rendered slot as an older one. Once an ordinal is known,
    /// it is the durable version/selection key. Keep the public legacy slot
    /// key for existing render tasks and pre-ordinal indexes.
    fileprivate var cardKey: String {
        key(at: imageIndex.map { "ordinal:\($0)" } ?? slot)
    }

    private func key(at position: String) -> String {
        let sequence = source?.sequence ?? -1
        let digest = source?.contentDigest ?? ""
        let speaker = source?.speakerDigest.map { "|\($0)" } ?? ""
        let variant = source?.candidate.map { "|swipe:\($0)" } ?? ""
        return "\(sequence)|\(digest)|\(position)|\(StoryIllustrationSource.digest(originalPrompt))\(speaker)\(variant)"
    }

    fileprivate func withSource(_ value: StoryIllustrationSource) -> Self {
        .init(source: value, slot: slot, originalPrompt: originalPrompt, imageIndex: imageIndex, promptCount: promptCount)
    }
}

/// The original array and fields remain readable. A version owns its own immutable
/// file. Selecting a version rewrites just the index and never re-encodes the image.
public struct StoryImageGalleryRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public internal(set) var sessionID: UUID?
    public let prompt: String
    public let fileName: String
    public let updatedAt: Date
    public internal(set) var scene: StoryIllustrationScene?
    /// Local card association only. Never change what was actually sent to the
    /// model, or treat an older image as a current reference without checking it.
    public internal(set) var linkedScene: StoryIllustrationScene?
    public var displayScene: StoryIllustrationScene? { linkedScene ?? scene }
    /// One immutable image can still appear in a retained prefix of several
    /// swipes. Each card has its own selection. Never duplicate the image or
    /// replace the provenance used for reference authorization.
    fileprivate struct Card: Codable, Equatable, Sendable {
        var scene: StoryIllustrationScene
        var selected: Bool
    }
    fileprivate var continuedCards: [Card]?

    fileprivate var cards: [Card] {
        guard let displayScene else { return [] }
        return [Card(scene: displayScene, selected: isSelected)] + (continuedCards ?? [])
    }

    public var continuedSequence: Int? {
        continuedCards?.isEmpty == false ? scene?.source?.sequence : nil
    }

    /// A gallery item has exactly one thumbnail. Its retake and version picker
    /// should operate on the currently selected answer, including after a swipe.
    public func presented(using sources: [Int: StoryIllustrationSource]) -> Self {
        guard let number = continuedSequence, let answer = sources[number],
              let card = continuedCards?.first(where: {
                  guard let origin = $0.scene.source else { return false }
                  return origin.sequence == number && origin.identifies(answer) && origin.contentDigest == answer.contentDigest
              }) else { return self }
        var row = self
        row.linkedScene = card.scene
        row.selected = card.selected
        return row
    }

    fileprivate mutating func updateCard(_ key: String, scene: StoryIllustrationScene? = nil, selected: Bool? = nil) {
        if displayScene?.cardKey == key {
            if let scene { linkedScene = scene }
            if let selected { self.selected = selected }
        } else if let index = continuedCards?.firstIndex(where: { $0.scene.cardKey == key }) {
            if let scene { continuedCards?[index].scene = scene }
            if let selected { continuedCards?[index].selected = selected }
        }
    }
    public internal(set) var selected: Bool?
    public let basePrompt: String?
    public let styleID: String?
    public let sourceSessionID: UUID?
    public let sourceImageID: UUID?
    public let sourceSequence: Int?
    public let inheritedFrom: UUID?
    public let previousImageID: UUID?
    public let take: StoryCinemaTake?
    public internal(set) var styleReference: Bool?
    /// Only an explicit choice after an edit can approve that revision for
    /// reference use. Re-linking a display card never grants this permission.
    public internal(set) var approvedStyleDigest: String?
    public internal(set) var approvedStyleCandidate: Int?
    public var styleScene: StoryIllustrationScene? {
        if let approvedStyleDigest, let approved = cards.first(where: {
            $0.scene.source?.contentDigest == approvedStyleDigest &&
                (approvedStyleCandidate == nil || $0.scene.source?.candidate == approvedStyleCandidate)
        }) {
            return approved.scene
        }
        return scene
    }

    /// Never pull a later shot, alternate response or unlocated plugin image into a retake.
    public func canSupplyStyle(to target: StoryIllustrationScene, targetOffset: Int = 0) -> Bool {
        guard styleReference == true, !isPluginImageCopy, let scene = styleScene, let origin = scene.source,
              let destination = target.source else { return false }
        if origin.sequence != destination.sequence { return origin.sequence < destination.sequence }
        // Ordinals are monotone only before applying retake offsets. If the earlier card
        // moved farther forward than this target, ordering cannot be inferred from its slot.
        guard origin.contentDigest == destination.contentDigest,
              origin.identifies(destination),
              (take?.offset ?? 0) <= targetOffset else { return false }
        if let a = scene.imageIndex, let b = target.imageIndex { return a <= b }
        return scene.key == target.key
    }

    public var isSelected: Bool { selected ?? true }

    public init(id: UUID = UUID(), sessionID: UUID?, prompt: String, fileName: String, updatedAt: Date,
                scene: StoryIllustrationScene? = nil, selected: Bool? = nil, basePrompt: String? = nil,
                styleID: String? = nil, sourceSessionID: UUID? = nil, sourceImageID: UUID? = nil,
                inheritedFrom: UUID? = nil, previousImageID: UUID? = nil, sourceSequence: Int? = nil,
                take: StoryCinemaTake? = nil, styleReference: Bool? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.prompt = prompt
        self.fileName = fileName
        self.updatedAt = updatedAt
        self.scene = scene
        self.selected = selected
        self.basePrompt = basePrompt
        self.styleID = styleID
        self.sourceSessionID = sourceSessionID
        self.sourceImageID = sourceImageID
        self.sourceSequence = sourceSequence
        self.inheritedFrom = inheritedFrom
        self.previousImageID = previousImageID
        self.take = take
        self.styleReference = styleReference
    }
}

/// Per-session lookup built with the gallery snapshot, never by reading the
/// filesystem or parsing previous chapters while a SwiftUI card is scrolling.
public struct StoryImageGalleryIndex: Sendable {
    public struct Match: Sendable {
        /// Per-card projections for inline version pickers. The standalone
        /// gallery still presents one row per file.
        public let records: [StoryImageGalleryRecord]
        public let versions: [UUID]
        public let selected: UUID?
        public let ambiguous: Bool
        public var hasPriorWork: Bool { selected != nil || ambiguous }
        fileprivate init(_ rows: [StoryImageGalleryRecord] = [], ambiguous: Bool = false) {
            records = rows
            versions = rows.map(\.id)
            selected = (rows.first(where: \.isSelected) ?? rows.first)?.id
            self.ambiguous = ambiguous
        }
    }

    private var versions: [String: [StoryImageGalleryRecord]] = [:]
    private var positions: [Int: [String: [String]]] = [:]
    private var legacy: [String: [StoryImageGalleryRecord]] = [:]
    public private(set) var hasSharedCards = false

    public init(_ records: [StoryImageGalleryRecord], sessionID: UUID?) {
        for row in records where row.sessionID == sessionID && !row.isPluginImageCopy {
            if row.continuedSequence != nil { hasSharedCards = true }
            for card in row.cards {
                let scene = card.scene
                let key = scene.cardKey
                if let source = scene.source, versions[key] == nil {
                    positions[source.sequence, default: [:]][scene.originalPrompt, default: []].append(key)
                }
                var projection = row
                if row.displayScene != scene { projection.linkedScene = scene }
                projection.selected = card.selected
                projection.continuedCards = nil
                versions[key, default: []].append(projection)
            }
            if row.displayScene?.source == nil, row.isSelected {
                let value = row.displayScene?.originalPrompt ?? row.prompt
                legacy[Self.normalized(value), default: []].append(row)
            }
        }
    }

    private static func normalized(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    public func match(_ target: StoryIllustrationScene, composedPrompt: String? = nil) -> Match {
        if let exact = versions[target.cardKey], let saved = exact.first?.displayScene,
           saved.imageIndex == nil || target.imageIndex == nil || saved.imageIndex == target.imageIndex {
            return Match(exact)
        }
        if let source = target.source, let keys = positions[source.sequence]?[target.originalPrompt] {
            var samePosition: [[StoryImageGalleryRecord]] = []
            var moved: [[StoryImageGalleryRecord]] = []
            var sameReply = false
            var distinct = true
            for key in keys {
                guard let rows = versions[key], let old = rows.first?.displayScene, let origin = old.source,
                      old.originalPrompt.utf8.elementsEqual(target.originalPrompt.utf8) else { continue }
                guard origin.identifies(source) else { continue }
                // Forks and restored swipes have new row IDs but identical prose.
                // In-place edits keep their row ID. Never match by prompt alone.
                let identical = origin.contentDigest == source.contentDigest
                let edited = origin.turnID != nil && origin.turnID == source.turnID
                guard identical || edited else { continue }
                sameReply = true
                if !identical || old.imageIndex == nil || target.imageIndex == nil || old.imageIndex == target.imageIndex {
                    distinct = false
                }
                if let a = old.promptCount, let b = target.promptCount, a != b { continue }
                if let a = old.imageIndex, let b = target.imageIndex {
                    guard a == b else { continue }
                    samePosition.append(rows)
                } else if old.slot == target.slot {
                    samePosition.append(rows)
                } else if target.promptCount == 1, (old.promptCount ?? 1) == 1 {
                    // Pre-ordinal indexes keep the rendered text slot. Removing
                    // a stray block can shift that slot without moving an image.
                    moved.append(rows)
                }
            }
            let candidates = samePosition.isEmpty ? moved : samePosition
            if let rows = candidates.first, candidates.count == 1 { return Match(rows) }
            // Older releases could re-draw one unchanged slot after each text
            // edit. Recover its selected image from the matching revision, or
            // from the newest proven position of this exact reply. Keep all
            // other versions in the gallery without arbitrarily merging them.
            if let revision = samePosition.first(where: {
                $0.first?.displayScene?.source?.contentDigest == source.contentDigest
            }) { return Match(revision) }
            if let id = source.turnID, let newest = samePosition.first(where: {
                $0.first?.displayScene?.source?.turnID == id
            }) { return Match(newest) }
            if sameReply {
                // A separate, known ordinal is a genuinely new shot, even if it
                // uses the same prompt as one already drawn in this very reply.
                return Match(ambiguous: !distinct)
            }
            return Match()
        }
        if let composedPrompt, let rows = legacy[Self.normalized(composedPrompt)] {
            guard rows.count == 1, (target.promptCount ?? 1) == 1 else { return Match(ambiguous: true) }
            return Match(rows)
        }
        return Match()
    }
}

extension StoryGenerationDraft {
    /// The confirmed prefix can differ from the database row when a plugin
    /// submitted a reviewed edit together with a continuation.
    public var illustrationPrefix: StoryTurn? { generationType == .continue ? continuation : nil }
}

/// Only a newly committed reply can arm its own frames. Loading an archive,
/// presenting a preview, recycling a card or showing a placeholder cannot.
/// These grants are deliberately transient and consumed before any await.
public struct StoryAutomaticIllustrations: Sendable {
    public struct Continuation: Sendable {
        fileprivate let source: StoryIllustrationSource
        fileprivate let before: [String]
        fileprivate let after: [String]
        fileprivate let counts: [String: Int]

        public init?(prefix: StoryTurn, saved: StoryTurn) {
            guard prefix.id != saved.id, prefix.sequence == saved.sequence,
                  prefix.canContinueReply, saved.canContinueReply,
                  !prefix.isHearingProjection, !saved.isHearingProjection,
                  saved.narration.utf8.starts(with: prefix.narration.utf8) else { return nil }
            let source = StoryIllustrationSource(turn: saved)
            guard StoryIllustrationSource(turn: prefix).speakerDigest == source.speakerDigest else { return nil }
            let before = Self.prompts(in: prefix.narration)
            let after = Self.prompts(in: saved.narration)
            guard after.starts(with: before, by: { $0.utf8.elementsEqual($1.utf8) }) else { return nil }
            self.source = source
            self.before = before
            self.after = after
            counts = Dictionary(after.map { ($0, 1) }, uniquingKeysWith: +)
        }

        fileprivate static func prompts(in text: String) -> [String] {
            StoryImageTagParser.split(text).compactMap {
                if case .imagePrompt(let prompt) = $0 { return prompt }
                return nil
            }
        }

    }

    private struct Reply: Sendable {
        var source: StoryIllustrationSource
        var started: Set<Int> = []
        var awaitingPrefix = false
        // Retain only new, still-unconsumed shots for the life of the view.
        var suffix: [Int: (prompt: String, count: Int)]?
        func owns(_ other: StoryIllustrationSource) -> Bool {
            source.turnID == other.turnID && source.contentDigest == other.contentDigest &&
                source.speakerDigest == other.speakerDigest && source.candidate == other.candidate
        }
    }
    private var replies: [Int: Reply] = [:]
    public init() {}

    public mutating func allow(_ source: StoryIllustrationSource, awaitingPrefix: Bool = false) {
        guard replies[source.sequence]?.owns(source) != true else { return }
        replies[source.sequence] = Reply(source: source, awaitingPrefix: awaitingPrefix)
    }

    @discardableResult
    public mutating func resume(_ continuation: Continuation) -> Bool {
        let source = continuation.source
        guard let reply = replies[source.sequence], reply.awaitingPrefix,
              reply.source.turnID == source.turnID else { return false }
        var slots: [Int: (prompt: String, count: Int)] = [:]
        for index in continuation.before.count..<continuation.after.count where !reply.started.contains(index) {
            let prompt = continuation.after[index]
            slots[index] = (prompt, continuation.counts[prompt] ?? 1)
        }
        replies[source.sequence]?.suffix = slots
        replies[source.sequence]?.awaitingPrefix = false
        return true
    }

    public mutating func followEdit(_ edit: StoryImageGalleryArchive.Edit) {
        guard edit.previous.turnID == edit.current.turnID,
              replies[edit.previous.sequence]?.owns(edit.previous) == true else { return }
        replies[edit.previous.sequence]?.source = edit.current
    }

    public mutating func claim(_ scene: StoryIllustrationScene, existing: StoryImageGalleryIndex.Match,
                               hasJob: Bool) -> Bool {
        guard let source = scene.source, let index = scene.imageIndex, index >= 0,
              replies[source.sequence]?.owns(source) == true else { return false }
        if replies[source.sequence]?.awaitingPrefix == true {
            // A tap or existing job while the prefix is being checked must
            // consume the slot as well. A passive mount is retried after load.
            if hasJob { replies[source.sequence]?.started.insert(index) }
            return false
        }
        if replies[source.sequence]?.suffix != nil {
            // A display regex can hide or replace a preceding occurrence.
            // Do not bill for an ambiguous repeated prompt.
            guard let slot = replies[source.sequence]?.suffix?[index],
                  slot.prompt.utf8.elementsEqual(scene.originalPrompt.utf8),
                  scene.promptCount == nil || scene.promptCount == slot.count else { return false }
            replies[source.sequence]?.suffix?[index] = nil
        }
        guard replies[source.sequence]?.started.insert(index).inserted == true else { return false }
        return !existing.hasPriorWork && !hasJob
    }
}

public enum StoryImageGalleryArchive {
    public enum Failure: Error, LocalizedError, Sendable {
        case invalidIndex, missingItem, duplicateSession, deletedSession

        public var errorDescription: String? {
            switch self {
            case .invalidIndex: "图片索引或文件无效，原数据已保留。"
            case .missingItem: "无法找到该版本的图片。"
            case .duplicateSession: "目标分支的画廊已存在，请刷新后重试。"
            case .deletedSession: "该会话已删除。"
            }
        }
    }

    public typealias Record = StoryImageGalleryRecord
    // A deletion makes already-running network callbacks ineligible to recreate the folder.
    // The lock serializes the file transaction, never a model request or any UI work.
    private struct State: Sendable {
        var deleted = Set<URL>()
        // If even the small recovery file cannot be written, keep only the
        // unsaved suffix in memory until a retry succeeds or the story is deleted.
        var unsaved: [URL: [Relink]] = [:]
    }
    private static let gate = OSAllocatedUnfairLock(initialState: State())

    private static func directory(_ id: UUID?, root: URL?) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let gallery = root ?? support.appendingPathComponent("YueJing", isDirectory: true)
            .appendingPathComponent("StoryImageGallery", isDirectory: true)
        return gallery.appendingPathComponent(id?.uuidString ?? "unassigned", isDirectory: true)
    }

    private static func check(_ path: URL, directory: Bool) throws {
        let info = try path.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
        guard info.isSymbolicLink != true, (directory ? info.isDirectory : info.isRegularFile) == true else {
            throw Failure.invalidIndex
        }
    }

    private static func validateFolder(_ path: URL) throws {
        let fm = FileManager.default
        let parent = path.deletingLastPathComponent()
        if fm.fileExists(atPath: parent.path) { try check(parent, directory: true) }
        if fm.fileExists(atPath: path.path) { try check(path, directory: true) }
    }

    private static func read(_ path: URL, sessionID: UUID?) throws -> [Record] {
        try validateFolder(path)
        let index = path.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        try check(index, directory: false)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var records = try decoder.decode([Record].self, from: Data(contentsOf: index))
        var ids = Set<UUID>()
        for index in records.indices {
            let record = records[index]
            let allowed = [record.id.uuidString + ".jpg", record.id.uuidString + ".image"]
            guard allowed.contains(record.fileName), ids.insert(record.id).inserted,
                  record.sessionID == nil || record.sessionID == sessionID else { throw Failure.invalidIndex }
            if record.sessionID == nil { records[index].sessionID = sessionID }
        }
        return records
    }

    private static func write(_ records: [Record], into path: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(records)
        try bytes.write(to: path.appendingPathComponent("index.json"), options: .atomic)
    }

    public static func isDeleted(sessionID: UUID, root: URL? = nil) -> Bool {
        let folder = directory(sessionID, root: root)
        return gate.withLock { $0.deleted.contains(folder) }
    }

    public static func records(sessionID: UUID?, root: URL? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { state in
            if state.deleted.contains(folder) { return [] }
            return try read(folder, sessionID: sessionID)
        }
    }

    public struct Edit: Codable, Equatable, Sendable {
        public let sessionID: UUID
        public let previous: StoryIllustrationSource
        public let current: StoryIllustrationSource
    }
    public static let didReconcileEdit = Notification.Name("YueJing.story.illustrationEdit")
    public static let didDeferReconciliation = Notification.Name("YueJing.story.illustrationDeferred")

    private struct Relink: Codable, Sendable {
        var edit: Edit
        var archived: StoryIllustrationSource?
        let order: StoryShotOrder
        let countsByDigest: [String: Int]

        init(edit: Edit, archived: StoryIllustrationSource?, order: StoryShotOrder, counts: [String: Int]) {
            self.edit = edit
            self.archived = archived
            self.order = order
            countsByDigest = Dictionary(uniqueKeysWithValues: counts.map { (Self.promptKey($0.key), $0.value) })
        }

        // Prompt counts use Swift String equality. Keep canonically equivalent
        // spellings together while StoryShotOrder verifies each exact slot.
        private static func promptKey(_ prompt: String) -> String {
            StoryIllustrationSource.digest(prompt.precomposedStringWithCanonicalMapping)
        }

        var recoveryCopy: Self {
            var copy = self
            copy.edit = Edit(sessionID: edit.sessionID, previous: edit.previous.withoutTitle,
                             current: edit.current.withoutTitle)
            copy.archived = archived?.withoutTitle
            return copy
        }

        func belongs(to sessionID: UUID) -> Bool {
            let old = edit.previous, current = edit.current
            guard edit.sessionID == sessionID, old.sequence > 0, old.sequence == current.sequence,
                  old.turnID != nil, current.turnID != nil, old.speakerDigest == current.speakerDigest else { return false }
            guard let archived else { return old.turnID == current.turnID && old.candidate == current.candidate }
            return old.turnID != current.turnID && archived.turnID == old.turnID &&
                archived.sequence == old.sequence && archived.contentDigest == old.contentDigest &&
                archived.speakerDigest == old.speakerDigest
        }

        func apply(to row: inout Record, preserving choices: Set<String> = []) -> Bool {
            let old = edit.previous, current = edit.current
            guard !row.isPluginImageCopy, let card = row.cards.first(where: {
                guard let source = $0.scene.source else { return false }
                return source.sequence == old.sequence && source.contentDigest == old.contentDigest &&
                    source.identifies(old)
            }) else { return false }
            let scene = card.scene
            let title = scene.source?.chapterTitle
            // An in-place plugin continuation moves the old answer to a
            // different swipe. It remains accessible in its own right.
            let rebind = archived != nil && (archived?.candidate != old.candidate || scene.source?.candidate == nil)
            if let archived, rebind {
                row.updateCard(scene.cardKey, scene: scene.withSource(archived.atChapter(title)))
            }
            guard let count = countsByDigest[Self.promptKey(scene.originalPrompt)],
                  let ordinal = order.ordinal(proposed: scene.imageIndex,
                                              slot: scene.imageIndex == nil ? scene.slot : nil,
                                              original: scene.originalPrompt) else {
                return rebind
            }
            let next = StoryIllustrationScene(source: current.atChapter(title), slot: scene.slot,
                originalPrompt: scene.originalPrompt, imageIndex: ordinal, promptCount: count)
            let superseded = !choices.isEmpty && choices.contains(next.cardKey)
            if archived == nil {
                row.updateCard(scene.cardKey, scene: next, selected: superseded ? false : nil)
            } else {
                guard !row.cards.contains(where: { $0.scene.cardKey == next.cardKey }) else { return rebind }
                if row.continuedCards == nil { row.continuedCards = [] }
                row.continuedCards?.append(.init(scene: next, selected: card.selected && !superseded))
            }
            return true
        }
    }

    /// Only outstanding renders need to follow edits that precede their file
    /// write. The short-lived registry contains no story text or image bytes.
    private struct Waiting: Sendable {
        let sessionID: UUID
        let sequence: Int
        var links: [Relink] = []
        var pickedCards: Set<String> = []
    }
    private static let pending = OSAllocatedUnfairLock(initialState: [UUID: Waiting]())

    public final class RenderTicket: Sendable {
        fileprivate let id = UUID()

        public init(sessionID: UUID?, scene: StoryIllustrationScene) {
            guard let sessionID, let number = scene.source?.sequence else { return }
            let key = id
            StoryImageGalleryArchive.pending.withLock { $0[key] = Waiting(sessionID: sessionID, sequence: number) }
        }
        deinit {
            let key = id
            StoryImageGalleryArchive.pending.withLock { $0[key] = nil }
        }
    }

    /// Called only after the edited turn commits. No image is copied or redrawn.
    /// Carry a verified association into a future fork even though the fork will
    /// assign new database IDs. A changed tag sequence cannot prove this mapping.
    @discardableResult
    public static func reconcileEdit(from original: StoryTurn, to updated: StoryTurn,
                                     sessionID: UUID, root: URL? = nil) throws -> Edit? {
        guard original.id == updated.id, original.sequence == updated.sequence,
              !original.isHearingProjection, !updated.isHearingProjection,
              original.canContinueReply, updated.canContinueReply,
              original.narration.range(of: "[img:", options: .caseInsensitive) != nil else { return nil }
        let old = StoryIllustrationSource(turn: original)
        let current = StoryIllustrationSource(turn: updated)
        guard old.contentDigest != current.contentDigest, old.speakerDigest == current.speakerDigest,
              old.candidate == current.candidate else { return nil }
        let segments = StoryImageTagParser.split(original.narration)
        let before: [String] = segments.compactMap { if case .imagePrompt(let p) = $0 { return p }; return nil }
        let after = StoryAutomaticIllustrations.Continuation.prompts(in: updated.narration)
        guard !before.isEmpty, before.elementsEqual(after, by: { $0.utf8.elementsEqual($1.utf8) }) else { return nil }
        let order = StoryShotOrder(text: original.narration, segments: segments)
        let counts = Dictionary(before.map { ($0, 1) }, uniquingKeysWith: +)
        let edit = Edit(sessionID: sessionID, previous: old, current: current)
        return try apply(.init(edit: edit, archived: nil, order: order, counts: counts), root: root)
    }

    /// Only the writer knows both the actual archived candidate and the
    /// approved (possibly plugin-edited) prefix. A swipe is never a continuation.
    @discardableResult
    static func reconcileContinuation(from archived: StoryTurn, prefix: StoryTurn, to updated: StoryTurn,
                                      sessionID: UUID, root: URL? = nil) throws -> Edit? {
        guard archived.id == prefix.id, archived.sequence == prefix.sequence, archived.canContinueReply,
              !archived.isHearingProjection,
              archived.narration.range(of: "[img:", options: .caseInsensitive) != nil,
              let plan = StoryAutomaticIllustrations.Continuation(prefix: prefix, saved: updated) else { return nil }
        let saved = StoryIllustrationSource(turn: archived)
        guard saved.speakerDigest == plan.source.speakerDigest else { return nil }
        let old = saved.atCandidate(prefix.envelope?.swipeIndex ?? 0)
        let segments = StoryImageTagParser.split(archived.narration)
        let before: [String] = segments.compactMap { if case .imagePrompt(let p) = $0 { return p }; return nil }
        let unchanged = before.elementsEqual(plan.before, by: { $0.utf8.elementsEqual($1.utf8) })
        guard !before.isEmpty, unchanged || saved.candidate != old.candidate else { return nil }
        let edit = Edit(sessionID: sessionID, previous: old, current: plan.source)
        return try apply(.init(edit: edit, archived: saved,
            order: StoryShotOrder(text: archived.narration, segments: segments),
            counts: unchanged ? plan.counts : [:]), root: root)
    }

    /// Only call after the text transaction commits. A failed index write has
    /// its own local recovery path and must never trigger another generation.
    static func reconcileAfterCommit(from original: StoryTurn, prefix: StoryTurn? = nil,
                                     to saved: StoryTurn, sessionID: UUID, root: URL? = nil) {
        do {
            if let prefix {
                try reconcileContinuation(from: original, prefix: prefix, to: saved, sessionID: sessionID, root: root)
            } else {
                try reconcileEdit(from: original, to: saved, sessionID: sessionID, root: root)
            }
        } catch Failure.deletedSession {
            return
        } catch {
            guard root == nil else { return }
            let previous = StoryIllustrationSource(turn: original).atCandidate((prefix ?? original).envelope?.swipeIndex ?? 0)
            let edit = Edit(sessionID: sessionID, previous: previous, current: StoryIllustrationSource(turn: saved))
            NotificationCenter.default.post(name: didDeferReconciliation, object: edit)
        }
    }

    private static func recoveryFile(_ folder: URL) -> URL {
        folder.appendingPathComponent("pending-links.json")
    }

    private static func deferred(in folder: URL, sessionID: UUID, state: State) throws -> [Relink] {
        let file = recoveryFile(folder)
        let suffix = state.unsaved[folder] ?? []
        guard FileManager.default.fileExists(atPath: file.path) else { return suffix }
        try validateFolder(folder)
        try check(file, directory: false)
        let saved = try JSONDecoder().decode([Relink].self, from: Data(contentsOf: file))
        guard saved.allSatisfy({ $0.belongs(to: sessionID) }) else { throw Failure.invalidIndex }
        return saved + suffix
    }

    // An unreadable recovery file must not stop a fork or an unrelated
    // successful edit. Retrying and saving still require the full prefix.
    private static func availableLinks(in folder: URL, sessionID: UUID, state: State) -> (links: [Relink], complete: Bool) {
        do { return (try deferred(in: folder, sessionID: sessionID, state: state), true) }
        catch { return (state.unsaved[folder] ?? [], false) }
    }

    /// A partial list is unsafe for automatic generation. Propagate any error
    /// reading the on-disk prefix even if this process holds a newer suffix.
    public static func pendingReconciliationSequences(sessionID: UUID, root: URL? = nil) throws -> Set<Int> {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { state in
            guard !state.deleted.contains(folder) else { return [] }
            let links = try deferred(in: folder, sessionID: sessionID, state: state)
            return Set(links.map { $0.edit.current.sequence })
        }
    }

    static func allowsAutomaticRender(sessionID: UUID, sequence: Int?, root: URL? = nil) -> Bool {
        guard let pending = try? pendingReconciliationSequences(sessionID: sessionID, root: root) else { return false }
        guard let sequence else { return pending.isEmpty }
        return !pending.contains(sequence)
    }

    /// Re-read the latest records instead of replacing the index with a stale
    /// snapshot. A later manual choice on the destination card takes priority.
    private static func replay(_ links: [Relink], into rows: inout [Record]) -> Bool {
        var changed = false
        for link in links {
            let chosen = Set(rows.flatMap(\.cards).filter(\.selected).map { $0.scene.cardKey })
            for index in rows.indices where link.apply(to: &rows[index], preserving: chosen) { changed = true }
        }
        return changed
    }

    /// Retry only the association. No model call, image write, new render
    /// permission or replay of plug-in outputs is involved.
    public static func retryReconciliation(sessionID: UUID, root: URL? = nil) throws -> Bool {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { state in
            guard !state.deleted.contains(folder) else { throw Failure.deletedSession }
            let links = try deferred(in: folder, sessionID: sessionID, state: state)
            guard !links.isEmpty else { return false }
            try validateFolder(folder)
            try check(folder.appendingPathComponent("index.json"), directory: false)
            var rows = try read(folder, sessionID: sessionID)
            if replay(links, into: &rows) { try write(rows, into: folder) }
            let file = recoveryFile(folder)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            state.unsaved[folder] = nil
            return true
        }
    }

    private enum RecoveryError: Error { case predecessorPending }

    private static func apply(_ link: Relink, root: URL?) throws -> Edit {
        let edit = link.edit, sessionID = edit.sessionID
        let folder = directory(sessionID, root: root)
        try gate.withLock { state in
            guard !state.deleted.contains(folder) else { throw Failure.deletedSession }
            // A render already in flight must follow the commit even when
            // updating the on-disk associations temporarily fails.
            pending.withLock { active in
                for key in Array(active.keys) where active[key]?.sessionID == sessionID &&
                    active[key]?.sequence == edit.previous.sequence {
                    active[key]?.links.append(link)
                }
            }
            do {
                let earlier = availableLinks(in: folder, sessionID: sessionID, state: state)
                // Keep dependent edits in order until their common prefix can
                // be restored. Unrelated turns remain independently writable.
                guard !earlier.links.contains(where: {
                    $0.edit.current.sequence == edit.previous.sequence &&
                    $0.edit.current.contentDigest == edit.previous.contentDigest &&
                    $0.edit.current.identifies(edit.previous)
                }) else { throw RecoveryError.predecessorPending }
                var rows = try read(folder, sessionID: sessionID)
                var changed = false
                for index in rows.indices where link.apply(to: &rows[index]) { changed = true }
                if changed { try write(rows, into: folder) }
                // A restored index can still be one edit behind an unreadable
                // recovery file. Keep this step for any cards that reappear
                // when that prefix becomes readable, including other versions.
                guard earlier.complete else { throw RecoveryError.predecessorPending }
            } catch {
                state.unsaved[folder, default: []].append(link.recoveryCopy)
                // Don't discard the in-memory suffix if the recovery file
                // itself is inaccessible. No original files are overwritten.
                try validateFolder(folder)
                let links = try deferred(in: folder, sessionID: sessionID, state: state)
                try JSONEncoder().encode(links).write(to: recoveryFile(folder), options: .atomic)
                state.unsaved[folder] = nil
                throw error
            }
        }
        if root == nil { NotificationCenter.default.post(name: didReconcileEdit, object: edit) }
        return edit
    }

    public static func imageURL(for record: Record, root: URL? = nil) throws -> URL {
        let folder = directory(record.sessionID, root: root)
        try validateFolder(folder)
        guard [record.id.uuidString + ".jpg", record.id.uuidString + ".image"].contains(record.fileName) else {
            throw Failure.invalidIndex
        }
        let path = folder.appendingPathComponent(record.fileName)
        try check(path, directory: false)
        return path
    }

    /// The caller validates the image format. A failed write leaves the previous index usable.
    public static func append(sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, basePrompt: String,
                              styleID: String, image: Data, previousID: UUID? = nil, root: URL? = nil,
                              take: StoryCinemaTake? = nil, ticket: RenderTicket? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { state in
            guard !state.deleted.contains(folder) else { throw Failure.deletedSession }
            try Task.checkCancellation()
            guard !image.isEmpty else { throw Failure.missingItem }
            var records = try read(folder, sessionID: sessionID)
            let key = scene.cardKey
            let waiting = ticket.flatMap { ticket -> Waiting? in
                let active = withExtendedLifetime(ticket) { pending.withLock { $0[ticket.id] } }
                guard let active, active.sessionID == sessionID, active.sequence == scene.source?.sequence else { return nil }
                return active
            }
            let keepPick = waiting?.pickedCards.contains(key) == true
            let links = waiting?.links ?? []
            var previous: UUID?
            let detached = records.first(where: { $0.id == previousID })?.displayScene
            let linkKey = detached?.source == nil && scene.source != nil ? detached?.cardKey : nil
            // Recover within the card from which the user started a redraw.
            // Its source file may also be visible on a different candidate.
            let recovered = previousID.flatMap { id in
                StoryImageGalleryIndex(records, sessionID: sessionID).match(scene).records
                    .first(where: { $0.id == id })?.displayScene?.cardKey
            }
            for index in records.indices {
                // A legacy image has no recoverable turn ordinal. Only an explicit redraw
                // from its own inline card can attach it to a newly identified scene.
                if (records[index].id == previousID && records[index].scene == nil) ||
                   (linkKey != nil && records[index].scene?.cardKey == linkKey) {
                    records[index].scene = scene
                }
                // A redraw may have started on the old revision. Never move
                // already migrated versions backwards to that stale digest.
                if let recovered, recovered != key, links.isEmpty { records[index].updateCard(recovered, scene: scene) }
                if records[index].id == previousID,
                   recovered != nil || records[index].cards.contains(where: { $0.scene.cardKey == key }) {
                    previous = previousID
                }
                if !keepPick { records[index].updateCard(key, selected: false) }
            }
            let id = UUID(), file = id.uuidString + ".image"
            var record = Record(id: id, sessionID: sessionID, prompt: prompt, fileName: file, updatedAt: Date(),
                                scene: scene, selected: !keepPick, basePrompt: basePrompt, styleID: styleID,
                                sourceSessionID: sessionID, sourceImageID: id, previousImageID: previous,
                                sourceSequence: scene.source?.sequence, take: take)
            if !links.isEmpty {
                var pickedDuringRender = keepPick
                for link in links where link.apply(to: &record) {
                    if let linked = record.displayScene?.cardKey, waiting?.pickedCards.contains(linked) == true {
                        pickedDuringRender = true
                    }
                }
                // An in-place edit also carried the selection from which
                // this redraw started. Only replace that exact version, and
                // only if the user has not picked again along the edit chain.
                if !pickedDuringRender, let previous, let recovered, recovered != key,
                   record.displayScene?.cardKey == recovered,
                   let index = records.firstIndex(where: { $0.id == previous }) {
                    records[index].updateCard(recovered, selected: false)
                }
                // A later explicit pick in the new answer must outlive a
                // slower request that was started from the older answer.
                let chosen = Set(records.flatMap(\.cards).filter(\.selected).map { $0.scene.cardKey })
                for card in record.cards where chosen.contains(card.scene.cardKey) {
                    record.updateCard(card.scene.cardKey, selected: false)
                }
            }
            records.insert(record, at: 0)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fileURL = folder.appendingPathComponent(file)
            try image.write(to: fileURL, options: .atomic)
            do {
                try Task.checkCancellation()
                try write(records, into: folder)
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }
            return records
        }
    }

    public static func select(_ id: UUID, sessionID: UUID?, root: URL? = nil,
                              for scene: StoryIllustrationScene? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { state in
            guard !state.deleted.contains(folder) else { throw Failure.deletedSession }
            var records = try read(folder, sessionID: sessionID)
            guard let chosen = records.first(where: { $0.id == id }), let key = scene?.cardKey ?? chosen.displayScene?.cardKey,
                  chosen.cards.contains(where: { $0.scene.cardKey == key }) else {
                throw Failure.missingItem
            }
            _ = try imageURL(for: chosen, root: root)
            for index in records.indices {
                let selected = records[index].id == id
                records[index].updateCard(key, selected: selected)
            }
            try Task.checkCancellation()
            try write(records, into: folder)
            if let sessionID, let sequence = (scene ?? chosen.displayScene)?.source?.sequence {
                pending.withLock { active in
                    for ticket in Array(active.keys) where active[ticket]?.sessionID == sessionID &&
                        active[ticket]?.sequence == sequence {
                        active[ticket]?.pickedCards.insert(key)
                    }
                }
            }
            return records
        }
    }

    /// Designate a local style guide without changing the version selected in the story.
    /// This mark matters only when the player also chooses the reference-based art style.
    public static func chooseStyleReference(_ id: UUID?, sessionID: UUID, root: URL? = nil,
                                            for scene: StoryIllustrationScene? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { state in
            guard !state.deleted.contains(folder) else { throw Failure.deletedSession }
            var records = try read(folder, sessionID: sessionID)
            var approved: StoryIllustrationSource?
            if let id {
                guard let chosen = records.first(where: { $0.id == id }),
                      chosen.scene?.source != nil, !chosen.isPluginImageCopy else { throw Failure.missingItem }
                _ = try imageURL(for: chosen, root: root)
                if let scene {
                    guard chosen.cards.contains(where: { $0.scene.cardKey == scene.cardKey }) else { throw Failure.missingItem }
                    approved = scene.source
                } else { approved = chosen.linkedScene?.source }
            }
            for index in records.indices {
                let selected = records[index].id == id
                records[index].styleReference = selected ? true : nil
                records[index].approvedStyleDigest = selected ? approved?.contentDigest : nil
                records[index].approvedStyleCandidate = selected ? approved?.candidate : nil
            }
            try Task.checkCancellation()
            try write(records, into: folder)
            return records
        }
    }

    /// Earlier gallery rows survive a swipe so the player can still inspect the old
    /// illustration. A file on disk alone is not proof that its reply is still active.
    static func styleReferencePathAndSource(for scene: StoryIllustrationScene, sessionID: UUID, targetOffset: Int = 0,
                                            root: URL? = nil) throws -> (path: String, source: StoryIllustrationSource)? {
        let rows = try records(sessionID: sessionID, root: root)
        guard let guide = rows.first(where: { $0.canSupplyStyle(to: scene, targetOffset: targetOffset) }),
              let source = guide.styleScene?.source else { return nil }
        return (try imageURL(for: guide, root: root).path, source)
    }

    public static func styleReferencePath(for scene: StoryIllustrationScene, sessionID: UUID, targetOffset: Int = 0, root: URL? = nil) throws -> String? {
        try styleReferencePathAndSource(for: scene, sessionID: sessionID, targetOffset: targetOffset, root: root)?.path
    }

    /// A pre-ordinal image can predate an edit in the previous app version.
    /// Resolve only those owners, before database row IDs change in the fork.
    /// No gallery lock is held while the caller consults the database.
    static func legacyTurnIDs(sessionID: UUID, through sequence: Int, root: URL? = nil) throws -> Set<UUID> {
        guard sequence > 0 else { return [] }
        let rows = try records(sessionID: sessionID, root: root)
        return Set(rows.compactMap { row -> UUID? in
            guard !row.isPluginImageCopy, let scene = row.displayScene, let owner = scene.source,
                  scene.imageIndex == nil || owner.candidate == nil,
                  owner.sequence > 0, owner.sequence <= sequence else { return nil }
            return owner.turnID
        })
    }

    private static func legacyLinks(_ rows: [Record], sessionID: UUID, retainedTurns: [StoryTurn]) throws
        -> [UUID: StoryIllustrationScene] {
        guard !retainedTurns.isEmpty else { return [:] }
        let old = rows.filter {
            !$0.isPluginImageCopy && ($0.displayScene?.imageIndex == nil || $0.displayScene?.source?.candidate == nil)
        }
        guard !old.isEmpty else { return [:] }
        let owners = Dictionary(grouping: old) { $0.displayScene?.source?.turnID }
        let index = StoryImageGalleryIndex(rows, sessionID: sessionID)
        var links = [UUID: StoryIllustrationScene]()
        for turn in retainedTurns where turn.canContinueReply {
            guard let pictures = owners[turn.id] else { continue }
            try Task.checkCancellation()
            let source = StoryIllustrationSource(turn: turn)
            guard pictures.contains(where: {
                $0.displayScene?.source?.candidate == nil || $0.displayScene?.source?.contentDigest != source.contentDigest
            }) else { continue }
            let parts = StoryImageTagParser.split(turn.narration)
            let order = StoryShotOrder(text: turn.narration, segments: parts)
            var counts = [String: Int]()
            for case let .imagePrompt(prompt) in parts { counts[prompt, default: 0] += 1 }
            for row in pictures {
                guard let shot = row.displayScene, let previous = shot.source, previous.sequence == turn.sequence,
                      previous.candidate == nil || previous.contentDigest != source.contentDigest,
                      let ordinal = order.ordinal(proposed: shot.imageIndex,
                          slot: shot.imageIndex == nil ? shot.slot : nil, original: shot.originalPrompt) else { continue }
                let target = StoryIllustrationScene(source: source.atChapter(previous.chapterTitle), slot: shot.slot,
                                                    originalPrompt: shot.originalPrompt, imageIndex: ordinal,
                                                    promptCount: counts[shot.originalPrompt])
                if index.match(target).versions.contains(row.id) { links[row.id] = target }
            }
        }
        return links
    }

    /// Preserve the intact prefix. For a transcript edit, the suffix map names only
    /// surviving replies, keyed by their former sequence. Swipes travel with the reply.
    /// Immutable files may share blocks, selection never does.
    public static func fork(from source: UUID, to destination: UUID, through sequence: Int,
                            remapped: [Int: Int] = [:], retainedTurns: [StoryTurn] = [], root: URL? = nil) throws {
        let original = directory(source, root: root), child = directory(destination, root: root)
        try gate.withLock { state in
            guard sequence >= 0, source != destination else { throw Failure.invalidIndex }
            guard remapped.allSatisfy({ $0.key > sequence && $0.value > sequence }),
                  Set(remapped.values).count == remapped.count else { throw Failure.invalidIndex }
            guard !state.deleted.contains(original), !state.deleted.contains(child) else { throw Failure.deletedSession }
            try Task.checkCancellation()
            let fm = FileManager.default
            guard !fm.fileExists(atPath: child.path) else { throw Failure.duplicateSession }
            var included = try read(original, sessionID: source).filter {
                guard let number = $0.scene?.source?.sequence else { return false }
                return number >= 0 && (number <= sequence || remapped[number] != nil)
            }
            guard !included.isEmpty else { return }
            // Copy the recovered projection without mutating the parent's
            // choices or moving its private retry state into the new branch.
            _ = replay(availableLinks(in: original, sessionID: source, state: state).links, into: &included)
            let restored = try legacyLinks(included, sessionID: source, retainedTurns: retainedTurns)
            let ids = Dictionary(uniqueKeysWithValues: included.map { ($0.id, UUID()) })
            let staging = child.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            do {
                var copied = [Record]()
                for row in included {
                    try Task.checkCancellation()
                    guard let id = ids[row.id], let scene = row.scene, let location = scene.source else {
                        throw Failure.invalidIndex
                    }
                    let number = remapped[location.sequence] ?? location.sequence
                    let moved = StoryIllustrationScene(source: location.atSequence(number), slot: scene.slot,
                                                        originalPrompt: scene.originalPrompt, imageIndex: scene.imageIndex,
                                                        promptCount: scene.promptCount)
                    let fileName = id.uuidString + ".image"
                    let oldURL = original.appendingPathComponent(row.fileName)
                    let newURL = staging.appendingPathComponent(fileName)
                    try check(oldURL, directory: false)
                    do { try fm.linkItem(at: oldURL, to: newURL) }
                    catch { try fm.copyItem(at: oldURL, to: newURL) }
                    var clone = Record(id: id, sessionID: destination, prompt: row.prompt, fileName: fileName,
                                         updatedAt: row.updatedAt, scene: moved, selected: row.selected,
                                         basePrompt: row.basePrompt, styleID: row.styleID,
                                         sourceSessionID: row.sourceSessionID ?? source, sourceImageID: row.sourceImageID ?? row.id,
                                         inheritedFrom: source, previousImageID: row.previousImageID.flatMap { ids[$0] },
                                         sourceSequence: row.sourceSequence ?? location.sequence, take: row.take,
                                         styleReference: row.styleReference)
                    clone.approvedStyleDigest = row.approvedStyleDigest
                    clone.approvedStyleCandidate = row.approvedStyleCandidate
                    clone.continuedCards = row.continuedCards?.compactMap { card in
                        guard let source = card.scene.source, source.sequence == location.sequence else { return nil }
                        return .init(scene: card.scene.withSource(source.atSequence(number)), selected: card.selected)
                    }
                    if let link = row.linkedScene ?? restored[row.id], let source = link.source {
                        clone.linkedScene = StoryIllustrationScene(source: source.atSequence(number), slot: link.slot,
                            originalPrompt: link.originalPrompt, imageIndex: link.imageIndex, promptCount: link.promptCount)
                    }
                    copied.append(clone)
                }
                try write(copied, into: staging)
                try Task.checkCancellation()
                try fm.moveItem(at: staging, to: child)
            } catch {
                try? fm.removeItem(at: staging)
                throw error
            }
        }
    }

    public static func clear(sessionID: UUID, root: URL? = nil) throws {
        let folder = directory(sessionID, root: root)
        try gate.withLock { state in
            try validateFolder(folder)
            state.deleted.insert(folder)
            state.unsaved[folder] = nil
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        }
    }
}
