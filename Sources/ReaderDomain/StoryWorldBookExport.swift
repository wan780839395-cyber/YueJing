import Foundation
import GRDB

public enum StoryWorldBookExportError: LocalizedError {
    case empty, changed, requiresScopeConfirmation
    public var errorDescription: String? {
        switch self {
        case .empty: return "请至少选择一条世界书设定。"
        case .changed: return "条目、分组或当前身份已变化，请重新选择并预览。"
        case .requiresScopeConfirmation: return "这份世界书含有原本专属的内容，请先选择导入范围。"
        }
    }
}

public struct StoryWorldBookExportSource: Sendable {
    public enum Group: Hashable, Sendable {
        case all, ungrouped, named(String)
    }
    public let session: StorySession?
    public let entries: [StoryWorldBookRecord]
    private let identity: StoryWorldBook.ActiveIdentity?

    static func read(sessionID: UUID?, groups: [String: String], in db: Database) throws -> Self {
        let session = try sessionID.map { try StoryWorldBookOwnership.session($0, in: db) }
        let rows = try LibraryStore.applicable(StoryWorldBookRecord.self, to: sessionID, in: db)
        return Self(session: session, entries: rows, groups: groups)
    }

    init(session: StorySession?, entries: [StoryWorldBookRecord], groups: [String: String]) {
        self.session = session
        let active = session.map { StoryWorldBook.ActiveIdentity($0) }
        identity = active
        self.entries = entries.compactMap { row in
            guard row.sessionID == nil || row.sessionID == session?.id.uuidString,
                  active?.accepts(row.worldBookOwner) ?? (row.worldBookOwner == .global) else { return nil }
            var result = row
            result.groupName = Self.group(groups[row.id]) ?? Self.group(row.groupName)
            return result
        }
    }

    private static func group(_ name: String?) -> String? {
        guard let value = name?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    public func allows(_ owner: StoryWorldBook.Owner) -> Bool {
        identity?.accepts(owner) ?? (owner == .global)
    }

    public func groups(for owner: StoryWorldBook.Owner) -> [Group] {
        let rows = matching(owner: owner)
        var result: [Group] = [.all]
        if rows.contains(where: { $0.groupName == nil }) { result.append(.ungrouped) }
        result += Set(rows.compactMap(\.groupName)).sorted().map(Group.named)
        return result
    }

    public func matching(owner: StoryWorldBook.Owner, group: Group = .all) -> [StoryWorldBookRecord] {
        entries.filter { row in
            guard row.worldBookOwner == owner else { return false }
            switch group {
            case .all: return true
            case .ungrouped: return row.groupName == nil
            case .named(let name): return name == row.groupName
            }
        }
    }

    func preview(owner: StoryWorldBook.Owner, group: Group, selecting ids: Set<String>,
                 includeAuthorFields: Bool) throws -> StoryWorldBookExportPreview {
        guard !ids.isEmpty else { throw StoryWorldBookExportError.empty }
        let rows = matching(owner: owner, group: group).filter { ids.contains($0.id) }
        guard allows(owner), rows.count == ids.count else { throw StoryWorldBookExportError.changed }
        let data = try StoryWorldBookJSON.encode(rows, extras: includeAuthorFields)
        return StoryWorldBookExportPreview(data: data, rows: rows, owner: owner, group: group,
            includesAuthorFields: includeAuthorFields, identity: identity)
    }

    func verified(_ preview: StoryWorldBookExportPreview) throws -> Data {
        guard preview.identity == identity else { throw StoryWorldBookExportError.changed }
        let current = try self.preview(owner: preview.owner, group: preview.group, selecting: Set(preview.rows.map(\.id)),
                                       includeAuthorFields: preview.includesAuthorFields)
        guard current.rows == preview.rows, current.data == preview.data else { throw StoryWorldBookExportError.changed }
        return preview.data
    }
}

public extension StoryWorldBookRecord {
    var hasPortableAuthorFields: Bool { triggers?.authorFields != nil }
}

public struct StoryWorldBookExportPreview: Sendable, Identifiable {
    public let id = UUID()
    public let data: Data
    public let rows: [StoryWorldBookRecord]
    public let owner: StoryWorldBook.Owner
    public let group: StoryWorldBookExportSource.Group
    public let includesAuthorFields: Bool
    let identity: StoryWorldBook.ActiveIdentity?
}

public extension LibraryStore {
    func storyWorldBookExportSource(sessionID: UUID?, legacyGroups: [String: String] = [:]) throws -> StoryWorldBookExportSource {
        try Task.checkCancellation()
        return try worldBookExportSource(sessionID: sessionID, groups: legacyGroups)
    }

    func previewStoryWorldBookExport(from source: StoryWorldBookExportSource, owner: StoryWorldBook.Owner,
                                     group: StoryWorldBookExportSource.Group = .all, selecting ids: Set<String>,
                                     includeAuthorFields: Bool = false, legacyGroups: [String: String] = [:]) throws -> StoryWorldBookExportPreview {
        let preview = try source.preview(owner: owner, group: group, selecting: ids, includeAuthorFields: includeAuthorFields)
        _ = try confirmStoryWorldBookExport(preview, legacyGroups: legacyGroups)
        return preview
    }

    func confirmStoryWorldBookExport(_ preview: StoryWorldBookExportPreview, legacyGroups: [String: String] = [:]) throws -> Data {
        let current = try storyWorldBookExportSource(sessionID: preview.identity?.sessionID, legacyGroups: legacyGroups)
        return try current.verified(preview)
    }

    /// Only a new, explicit choice can bind imported text. Re-read the active
    /// identity. No UUID, card fingerprint or local timer is taken from JSON.
    func importScopedStoryWorldBook(_ entries: [StoryWorldBookEntry], owner: StoryWorldBook.Owner,
                                    sessionID: UUID?) throws -> Int {
        guard !entries.isEmpty else { throw StoryWorldBookExportError.empty }
        let current = try storyWorldBookExportSource(sessionID: sessionID)
        guard current.allows(owner) else { throw StoryWorldBookExportError.changed }
        let records = try entries.map { entry -> StoryWorldBookRecord in
            try Task.checkCancellation()
            var entry = entry
            entry.triggers.assignOwner(owner)
            entry.triggers.wasIdentityBound = nil
            return StoryWorldBookRecord(entry: entry, sessionID: owner.isGlobal ? nil : sessionID)
        }
        try insertStoryWorldBookEntries(records)
        return records.count
    }
}
