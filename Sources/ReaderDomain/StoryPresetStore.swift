import Foundation
import GRDB

public enum StoryPresetStorageError: Error, LocalizedError {
    case invalidFile, tooLarge, unavailable, blocked, storage, changed, protectedExtensionEdit
    public var errorDescription: String? {
        switch self {
        case .invalidFile: return "请选择可读取的 JSON 文件，不要选择目录或链接。"
        case .tooLarge: return "预设超过 64 MiB，未导入。"
        case .unavailable: return "找不到这个预设版本。"
        case .blocked: return "这个预设有未支持的设置，不能用于新故事。"
        case .changed: return "预设已在其他页面更新，请重新打开后再编辑。"
        case .protectedExtensionEdit: return "这次修改涉及受保护的设置，或无法对应原条目。预设未更新，请重新打开后核对。"
        case .storage: return "预设未能读取或保存，请重试。"
        }
    }
}

extension LibraryService {
    public func chooseStoryPresetRegexBinding(_ preferBound: Bool, for version: StoryPresetVersion) async throws -> StoryPresetVersion {
        try Task.checkCancellation()
        let updated = try version.selectingRegexBinding(preferBound)
        try Task.checkCancellation()
        return try await store.editStoryPreset(updated, replacing: version)
    }

    /// Read only a user-picked local/provider file; no bookmarks, logs or networking.
    public func importStoryPreset(from url: URL, allowNewRegex: Bool? = true) async throws -> StoryPresetVersion {
        guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw StoryPresetStorageError.invalidFile }
        let bytes = try Self.readPresetFile(url)
        try Task.checkCancellation()
        let name = url.deletingPathExtension().lastPathComponent
        var version: StoryPresetVersion
        do {
            version = try StoryPresetParser.parse(bytes, fallbackName: name)
        } catch StoryPresetParseError.fallbackGroup {
            // Ambiguity is an editing state, not permission to mix two characters' instructions.
            version = try StoryPresetParser.parse(bytes, fallbackName: name, selectedOrderIndex: 0)
            version.issues.append("请先选择要使用的提示词排序组。")
            version.summary = .init(id: version.summary.id, name: version.summary.name, canSelect: false)
        }
        // Insert only. An identical import still belongs to the saved snapshot.
        return try await store.saveStoryPreset(version.applyingInitialRegexChoice(allowNewRegex))
    }

    /// Only the player's selection in the workshop can decide an older, pending
    /// version. Display, automatic activation and script proposals are read-only.
    public func storyPresetForPlayerSelection(id: String, allowNewRegex: Bool) async throws -> StoryPresetVersion {
        let current = try await store.storyPreset(id: id)
        guard current.summary.canSelect else { throw StoryPresetStorageError.blocked }
        let selected = current.applyingInitialRegexChoice(allowNewRegex)
        guard selected.presetRegexAuthorization != current.presetRegexAuthorization else { return current }
        try Task.checkCancellation()
        return try await store.editStoryPreset(selected, replacing: current)
    }

    public func updateStoryPresetVersion(_ version: StoryPresetVersion) async throws -> StoryPresetVersion {
        try await store.updateStoryPreset(version)
    }

    public func editStoryPreset(_ snapshot: StoryPresetVersion, replacing expected: StoryPresetVersion,
                                selectingOrder index: Int? = nil) async throws -> StoryPresetVersion {
        let value = try index.map { try snapshot.selectingOrder($0) } ?? snapshot
        try Task.checkCancellation()
        return try await store.editStoryPreset(value, replacing: expected)
    }

    public func exportStoryPreset(_ snapshot: StoryPresetVersion) throws -> Data {
        try Task.checkCancellation()
        return try snapshot.exportSillyTavernJSON()
    }

    private static func readPresetFile(_ url: URL) throws -> Data {
        let limit = StoryBuffer.maxBytes
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        func check(_ file: URL) throws {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw StoryPresetStorageError.invalidFile }
            if let size = info.fileSize, size > limit { throw StoryPresetStorageError.tooLarge }
        }
        do {
            try check(url)
            var coordinationError: NSError?
            var result: Result<Data, Error> = .failure(StoryPresetStorageError.invalidFile)
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { local in
                result = Result {
                    try check(local)
                    let handle = try FileHandle(forReadingFrom: local)
                    defer { try? handle.close() }
                    var data = Data()
                    while let part = try handle.read(upToCount: min(65536, limit + 1 - data.count)), !part.isEmpty {
                        try Task.checkCancellation()
                        data.append(part)
                        guard data.count <= limit else { throw StoryPresetStorageError.tooLarge }
                    }
                    return data
                }
            }
            guard coordinationError == nil else { throw StoryPresetStorageError.invalidFile }
            return try result.get()
        } catch is CancellationError { throw CancellationError() }
        catch let e as StoryPresetStorageError { throw e }
        catch { throw StoryPresetStorageError.invalidFile }
    }
}

extension LibraryStore {
    // No suspension between the actor's version check and update.
    func editStoryPreset(_ value: StoryPresetVersion, replacing expected: StoryPresetVersion) throws -> StoryPresetVersion {
        guard value.summary.id == expected.summary.id, try storyPreset(id: value.summary.id) == expected else {
            throw StoryPresetStorageError.changed
        }
        return try updateStoryPreset(value)
    }
}

enum StoryPresetRows {
    static func delete(_ id: String, in db: Database) throws {
        try Task.checkCancellation()
        try db.execute(sql: "UPDATE storySessions SET presetID = NULL WHERE presetID = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM storyPresetVersions WHERE id = ?", arguments: [id])
        guard db.changesCount == 1 else { throw StoryPresetStorageError.unavailable }
    }

    static func list(_ db: Database) throws -> [StoryPresetSummary] {
        try Row.fetchAll(db, sql: "SELECT id,name,canSelect FROM storyPresetVersions ORDER BY importedAt DESC,id").map {
            StoryPresetSummary(id: $0["id"], name: $0["name"], canSelect: $0["canSelect"])
        }
    }

    static func read(_ id: String, in db: Database) throws -> StoryPresetVersion {
        try inspected(id, in: db).value
    }

    static func inspected(_ id: String, in db: Database) throws -> (value: StoryPresetVersion, prior: Data?) {
        guard let data = try Data.fetchOne(db, sql: "SELECT snapshot FROM storyPresetVersions WHERE id=?", arguments: [id]) else {
            throw StoryPresetStorageError.unavailable
        }
        var value = try JSONDecoder().decode(StoryPresetVersion.self, from: data)
        guard value.summary.id == id, value.summary.canSelect == value.issues.isEmpty else { throw StoryPresetStorageError.storage }
        var changed = try value.removeUploadCopies(checkDocument: true)
        // Existing imports already carry the archive. Derive its page projection
        // once on the store actor, without resetting any edited entries or grants.
        if value.promptExtensionFields == nil, let source = value.sourceDocument,
           var reader = try? StoryPresetJSONReader(source), let root = try? reader.read().object {
            restoreRegexTargets(in: &value, from: root)
            value.capturePromptExtensions(from: root)
            changed = true
        }
        return (value, changed ? data : nil)
    }

    // Older imports collapsed an empty or non-integer target list into the
    // default input/reply scope. Use the already decoded archive once. Match
    // the complete old projection including order, switches and binding choice.
    private static func restoreRegexTargets(in value: inout StoryPresetVersion, from root: StoryPresetParser.Object) {
        guard value.regexRules.contains(where: { $0.placement.isEmpty }) else { return }
        let bound = value.prefersBoundRegex
        let prior = StoryPresetParser.regexProjection(root, preferBound: bound, legacyPlacement: true)
        guard prior.rules == value.regexRules else { return }
        let current = StoryPresetParser.regexProjection(root, preferBound: bound)
        let defaults = [StoryRegexPipeline.Placement.action.rawValue, StoryRegexPipeline.Placement.narration.rawValue]
        for (index, rule) in zip(prior.rules.indices, current.rules) {
            let old = prior.rules[index]
            // An upgrade may narrow a display or prompt filter. It must never
            // start writing to stored text or add targets to an existing rule.
            guard old.placement.isEmpty, !old.stages.contains(.source),
                  rule.placement.allSatisfy(defaults.contains) else { continue }
            value.regexRules[index] = rule
        }
        if value.regexRules == current.rules { value.regexConflictCount = current.conflicts }
    }

    static func insert(_ incoming: StoryPresetVersion, in db: Database) throws -> StoryPresetVersion {
        try Task.checkCancellation()
        var value = incoming
        try value.removeUploadCopies(checkDocument: true)
        let s = value.summary
        let encoded = try JSONEncoder().encode(value)
        try db.execute(sql: """
            INSERT INTO storyPresetVersions(id,name,canSelect,snapshot,importedAt) VALUES(?,?,?,?,?)
            ON CONFLICT(id) DO NOTHING
            """, arguments: [s.id, s.name, s.canSelect, encoded, Date().timeIntervalSinceReferenceDate])
        let inspected = try Self.inspected(s.id, in: db)
        let stored = inspected.value
        if stored.snapshotRevision == 5, value.snapshotRevision == 6 {
            // V5 already owns the user's selected order, dormant entries,
            // regex source and task grants. The new field is independent of
            // those choices, even when the file's default order differs.
            var upgraded = stored
            if let text = value.chatFormat?.sendIfEmpty, upgraded.chatFormat?.sendIfEmpty == nil {
                var format = upgraded.chatFormat ?? .init()
                format.sendIfEmpty = text
                upgraded.chatFormat = format
            }
            upgraded.logUploadNotice = stored.logUploadNotice ?? value.logUploadNotice
            upgraded.snapshotRevision = value.snapshotRevision
            return try update(upgraded, in: db)
        }
        if stored.snapshotRevision < value.snapshotRevision {
            var upgraded = value
            upgraded.presetRegexAuthorization = stored.presetRegexAuthorization
            if stored.snapshotRevision >= 1 {
                // Same raw-file SHA: the previous editor could change entries, not insert or reorder them.
                let existing = Dictionary(stored.entries.map { (Data($0.identifier.utf8), $0) }, uniquingKeysWith: { first, _ in first })
                upgraded.entries = value.entries.map { imported in
                    guard var edited = existing[Data(imported.identifier.utf8)] else { return imported }
                    if stored.snapshotRevision < 4 { edited.injectionTriggers = imported.injectionTriggers }
                    edited.forbidOverrides = imported.forbidOverrides
                    return edited
                }
                let tasks = Dictionary(stored.scheduledTasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                upgraded.scheduledTasks = value.scheduledTasks.map { imported in
                    guard var edited = tasks[imported.id] else { return imported }
                    edited.helperScriptJSON = imported.helperScriptJSON
                    edited.taskExtensionJSON = imported.taskExtensionJSON
                    edited.presetStart = imported.presetStart
                    edited.requiresModelBinding = imported.requiresModelBinding
                    return edited
                }
                let ids = Set(value.scheduledTasks.map(\.id))
                upgraded.scheduledTasks += stored.scheduledTasks.filter { !ids.contains($0.id) }
                if var format = stored.chatFormat {
                    format.fillMissingTemplates(from: value.chatFormat)
                    upgraded.chatFormat = format
                }
            }
            return try update(upgraded, in: db)
        }
        // Reimport of the exact same file can fill the notice omitted by an earlier
        // snapshot. Never replace an edited order, task authorization or regex choice.
        if stored.logUploadNotice == nil, let notice = value.logUploadNotice {
            var refreshed = stored
            refreshed.logUploadNotice = notice
            return try update(refreshed, in: db)
        }
        try Task.checkCancellation()
        if inspected.prior != nil { try rewriteCleanSnapshot(stored, replacing: inspected.prior, in: db) }
        return stored
    }

    static func rewriteCleanSnapshot(_ version: StoryPresetVersion, replacing prior: Data?, in db: Database) throws {
        guard let prior else { return }
        try Task.checkCancellation()
        try db.execute(sql: "UPDATE storyPresetVersions SET snapshot=? WHERE id=? AND snapshot=?",
                       arguments: [try JSONEncoder().encode(version), version.summary.id, prior])
        guard db.changesCount == 1 else { throw StoryPresetStorageError.changed }
    }

    static func update(_ supplied: StoryPresetVersion, in db: Database) throws -> StoryPresetVersion {
        try Task.checkCancellation()
        var version = supplied
        try version.removeUploadCopies(checkDocument: true)
        // Preserve import diagnostics, but recompute edit-time checks (including re-enabling history).
        let missingHistory = "chatHistory 缺失或未启用。"
        let invalidEntry = "启用条目的角色、正文或注入设置无效。"
        var issues = version.issues.filter { $0 != missingHistory && $0 != invalidEntry }
        let active = version.entries.filter(\.enabled)
        if active.filter(\.isHistory).count != 1 { issues.append(missingHistory) }
        if active.contains(where: { entry in
            if entry.isHistory { return entry.identifier != "chatHistory" || !entry.content.isEmpty }
            return entry.identifier == "chatHistory" || !["system", "user", "assistant"].contains(entry.role)
                || entry.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(0...1).contains(entry.injectionPosition) || entry.injectionDepth < 0
        }) { issues.append(invalidEntry) }
        let summary = StoryPresetSummary(id: version.summary.id, name: version.summary.name, canSelect: issues.isEmpty)
        var updated = version
        updated.summary = summary
        updated.issues = issues
        try db.execute(sql: "UPDATE storyPresetVersions SET name=?,canSelect=?,snapshot=? WHERE id=?",
                       arguments: [summary.name, summary.canSelect, try JSONEncoder().encode(updated), summary.id])
        guard db.changesCount == 1 else { throw StoryPresetStorageError.unavailable }
        try Task.checkCancellation()
        return updated
    }

    static func bind(_ id: String, session: UUID, in db: Database) throws {
        try db.execute(sql: """
            UPDATE storySessions SET presetID=? WHERE id=? AND presetID IS NULL
                AND EXISTS(SELECT 1 FROM storyPresetVersions WHERE id=? AND canSelect=1)
            """, arguments: [id, session.uuidString, id])
        guard db.changesCount == 1 else { throw StoryPresetStorageError.blocked }
    }

    static func protect<T>(_ operation: () throws -> T) throws -> T {
        do { return try operation() }
        catch is CancellationError { throw CancellationError() }
        catch let error as StoryPresetStorageError { throw error }
        catch { throw StoryPresetStorageError.storage }
    }
}
