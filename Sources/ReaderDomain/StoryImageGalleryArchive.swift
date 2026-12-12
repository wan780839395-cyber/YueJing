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

    public init(turn: StoryTurn, chapterTitle: String? = nil) {
        self.init(sequence: turn.sequence, turnID: turn.id, text: turn.narration, chapterTitle: chapterTitle)
    }

    public init(opening: String, chapterTitle: String? = nil) {
        self.init(sequence: 0, turnID: nil, text: opening, chapterTitle: chapterTitle)
    }

    private init(sequence: Int, turnID: UUID?, text: String, chapterTitle: String?) {
        self.sequence = sequence
        self.turnID = turnID
        self.contentDigest = Self.digest(text)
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

    static func digest(_ string: String) -> String {
        Data(SHA256.hash(data: Data(string.utf8))).base64EncodedString()
    }
}

public struct StoryIllustrationScene: Codable, Equatable, Sendable {
    public let source: StoryIllustrationSource?
    public let slot: String
    public let originalPrompt: String

    public init(source: StoryIllustrationSource?, slot: String, originalPrompt: String) {
        self.source = source
        self.slot = slot
        self.originalPrompt = originalPrompt
    }

    public var key: String {
        let sequence = source?.sequence ?? -1
        let digest = source?.contentDigest ?? ""
        return "\(sequence)|\(digest)|\(slot)|\(StoryIllustrationSource.digest(originalPrompt))"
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
    public internal(set) var selected: Bool?
    public let basePrompt: String?
    public let styleID: String?
    public let sourceSessionID: UUID?
    public let sourceImageID: UUID?
    public let sourceSequence: Int?
    public let inheritedFrom: UUID?
    public let previousImageID: UUID?

    public var isSelected: Bool { selected ?? true }

    public init(id: UUID = UUID(), sessionID: UUID?, prompt: String, fileName: String, updatedAt: Date,
                scene: StoryIllustrationScene? = nil, selected: Bool? = nil, basePrompt: String? = nil,
                styleID: String? = nil, sourceSessionID: UUID? = nil, sourceImageID: UUID? = nil,
                inheritedFrom: UUID? = nil, previousImageID: UUID? = nil, sourceSequence: Int? = nil) {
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
    private static let gate = OSAllocatedUnfairLock(initialState: Set<URL>())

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
        return gate.withLock { $0.contains(folder) }
    }

    public static func records(sessionID: UUID?, root: URL? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { deleted in
            if deleted.contains(folder) { return [] }
            return try read(folder, sessionID: sessionID)
        }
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
                              styleID: String, image: Data, previousID: UUID? = nil, root: URL? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { deleted in
            guard !deleted.contains(folder) else { throw Failure.deletedSession }
            try Task.checkCancellation()
            guard !image.isEmpty else { throw Failure.missingItem }
            var records = try read(folder, sessionID: sessionID)
            let key = scene.key
            var previous: UUID?
            let detached = records.first(where: { $0.id == previousID })?.scene
            let linkKey = detached?.source == nil && scene.source != nil ? detached?.key : nil
            for index in records.indices {
                // A legacy image has no recoverable turn ordinal. Only an explicit redraw
                // from its own inline card can attach it to a newly identified scene.
                if (records[index].id == previousID && records[index].scene == nil) ||
                   (linkKey != nil && records[index].scene?.key == linkKey) {
                    records[index].scene = scene
                }
                guard records[index].scene?.key == key else { continue }
                if records[index].id == previousID { previous = previousID }
                records[index].selected = false
            }
            let id = UUID(), file = id.uuidString + ".image"
            let record = Record(id: id, sessionID: sessionID, prompt: prompt, fileName: file, updatedAt: Date(),
                                scene: scene, selected: true, basePrompt: basePrompt, styleID: styleID,
                                sourceSessionID: sessionID, sourceImageID: id, previousImageID: previous,
                                sourceSequence: scene.source?.sequence)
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

    public static func select(_ id: UUID, sessionID: UUID?, root: URL? = nil) throws -> [Record] {
        let folder = directory(sessionID, root: root)
        return try gate.withLock { deleted in
            guard !deleted.contains(folder) else { throw Failure.deletedSession }
            var records = try read(folder, sessionID: sessionID)
            guard let chosen = records.first(where: { $0.id == id }), let key = chosen.scene?.key else {
                throw Failure.missingItem
            }
            _ = try imageURL(for: chosen, root: root)
            for index in records.indices where records[index].scene?.key == key {
                let selected = records[index].id == id
                records[index].selected = selected
            }
            try Task.checkCancellation()
            try write(records, into: folder)
            return records
        }
    }

    /// Preserve the intact prefix. For a transcript edit, the suffix map names only
    /// surviving replies, keyed by their former sequence. Swipes travel with the reply.
    /// Immutable files may share blocks, selection never does.
    public static func fork(from source: UUID, to destination: UUID, through sequence: Int,
                            remapped: [Int: Int] = [:], root: URL? = nil) throws {
        let original = directory(source, root: root), child = directory(destination, root: root)
        try gate.withLock { deleted in
            guard sequence >= 0, source != destination else { throw Failure.invalidIndex }
            guard remapped.allSatisfy({ $0.key > sequence && $0.value > sequence }),
                  Set(remapped.values).count == remapped.count else { throw Failure.invalidIndex }
            guard !deleted.contains(original), !deleted.contains(child) else { throw Failure.deletedSession }
            try Task.checkCancellation()
            let fm = FileManager.default
            guard !fm.fileExists(atPath: child.path) else { throw Failure.duplicateSession }
            let included = try read(original, sessionID: source).filter {
                guard let number = $0.scene?.source?.sequence else { return false }
                return number >= 0 && (number <= sequence || remapped[number] != nil)
            }
            guard !included.isEmpty else { return }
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
                                                        originalPrompt: scene.originalPrompt)
                    let fileName = id.uuidString + ".image"
                    let oldURL = original.appendingPathComponent(row.fileName)
                    let newURL = staging.appendingPathComponent(fileName)
                    try check(oldURL, directory: false)
                    do { try fm.linkItem(at: oldURL, to: newURL) }
                    catch { try fm.copyItem(at: oldURL, to: newURL) }
                    copied.append(Record(id: id, sessionID: destination, prompt: row.prompt, fileName: fileName,
                                         updatedAt: row.updatedAt, scene: moved, selected: row.selected,
                                         basePrompt: row.basePrompt, styleID: row.styleID,
                                         sourceSessionID: row.sourceSessionID ?? source, sourceImageID: row.sourceImageID ?? row.id,
                                         inheritedFrom: source, previousImageID: row.previousImageID.flatMap { ids[$0] },
                                         sourceSequence: row.sourceSequence ?? location.sequence))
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
        try gate.withLock { deleted in
            try validateFolder(folder)
            deleted.insert(folder)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        }
    }
}
