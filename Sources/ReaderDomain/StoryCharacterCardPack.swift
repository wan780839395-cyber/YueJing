import Foundation

/// A reviewed static data block, never the HTML page or its executable builder.
public struct StoryCharacterCardPack: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case unreadable, missing, malformed, ambiguous, noSelection, conflict, changed, incompatible, duplicate, divergentCopies

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "无法读取本机 UTF‑8 文件。请确认文件已下载。"
            case .missing: return "没有找到明确的 payload 数据块。这里仅支持含独立数据的构建器 HTML。"
            case .malformed: return "数据块格式不完整。需要 application/json 中的 Base64、UTF‑8 JSON 和完整的脚本或文字规范。"
            case .ambiguous: return "发现多个数据块，无法确认应使用哪一份。"
            case .noSelection: return "请至少选择一项要附入的内容。"
            case .conflict: return "脚本名称或标识冲突。请逐项选择替换目标，不能向同一位置写入两次。"
            case .changed: return "卡库原件已移除或校验失败，无法继续。请重新选择角色卡。"
            case .incompatible: return "无法完整核对这份卡片或目标条目，未生成新版。"
            case .duplicate: return "卡库已有相同版本，未覆盖原件。"
            case .divergentCopies: return "原卡外层和 data 中的待改内容不同。请先核对两份数据，未生成新版。"
            }
        }
    }

    public struct Counts: Equatable, Sendable {
        public let scripts, activeScripts, entries, activeEntries, regexes, activeRegexes, alternates: Int
        init(_ card: StoryTavernCard) {
            scripts = card.helperScripts.count
            activeScripts = card.helperScripts.filter(\.enabled).count
            entries = card.worldBookEntries.count
            activeEntries = card.worldBookEntries.filter(\.enabled).count
            regexes = card.regexRules.count
            activeRegexes = card.regexRules.filter(\.enabled).count
            alternates = card.alternateGreetings.count
        }
    }

    public struct Conflict: Sendable, Identifiable {
        public let id: Int
        public let name: String
        public let matchesID, matchesName, enabled: Bool
    }

    public struct Script: Sendable, Identifiable {
        public let id: String
        public let name, content: String
        public let enabled: Bool
        public let conflicts: [Conflict]
        public let hasReservedID: Bool
        fileprivate let scriptID: String
        fileprivate let row: Data
    }

    public struct BookTarget: Sendable, Identifiable {
        public let id: Int
        public let label, content: String
        public let enabled: Bool
    }

    public enum Action: Hashable, Sendable {
        case skip, append, replaceContent(Int)
    }

    public struct Selection: Equatable, Sendable {
        public var scripts: [String: Action] = [:]
        public var proseTarget: Int?
        public var includePNG = false
        public var hasChanges: Bool { proseTarget != nil || scripts.values.contains { $0 != .skip } }
        public init() {}
    }

    public struct Output: Sendable {
        public let file: StoryCharacterCardExport
        public let counts: Counts
        public let added, replaced: Int
        public let appendedProse: Bool
        let sourceID: String
    }

    public let scripts: [Script]
    public let prose: String?
    public let targets: [BookTarget]
    public let counts: Counts
    public let supportsPNG: Bool
    fileprivate let sourceID: String

    fileprivate typealias Object = [String: Any]
    fileprivate typealias Source = StoryTavernCardParser.SourceDocument

    fileprivate init(id: String, source: Source, png: Bool, html: Data) throws {
        sourceID = id
        counts = Counts(source.card)
        supportsPNG = png
        var reader = try StoryCharacterCardPayload(html: html)
        let payload = try reader.read()
        let text = payload["proseSpec"] as? String
        prose = text?.contains(where: { !$0.isWhitespace }) == true ? text : nil
        let keys = payload.keys.filter { key in
            let number = key.dropFirst("script".count)
            return key.hasPrefix("script") && !number.isEmpty && number.utf8.allSatisfy { (48...57).contains($0) }
        }.sorted { left, right in
            let order = left.compare(right, options: .numeric)
            return order == .orderedSame ? left < right : order == .orderedAscending
        }
        let nested = source.root["data"] as? Object
        let body = nested ?? source.root
        let outerExtensions = source.root["extensions"] as? Object
        let innerExtensions = nested?["extensions"] as? Object
        let helper = innerExtensions?["tavern_helper"] as? Object ?? outerExtensions?["tavern_helper"] as? Object
        let reserved = StoryTavernCardParser.helperIDs(in: helper?["scripts"] as? [Any] ?? [], reservedOnly: true)
        scripts = try keys.map { key in
            guard let row = payload[key] as? Object, row["type"] as? String == "script",
                  row["scripts"] == nil, row["children"] == nil,
                  let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
                  let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let content = row["content"] as? String, content.contains(where: { !$0.isWhitespace })
            else { throw Failure.malformed }
            do { try StoryTavernHelperSummary.validateControls(row) }
            catch { throw Failure.malformed }
            let conflicts = source.card.helperScripts.enumerated().compactMap { index, existing -> Conflict? in
                let sameID = existing.id == id
                let sameName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines) == name
                guard sameName || sameID else { return nil }
                return .init(id: index, name: existing.name, matchesID: sameID,
                             matchesName: sameName, enabled: existing.enabled)
            }
            let data = try JSONSerialization.data(withJSONObject: StoryTavernHostData.sanitized(row), options: .sortedKeys)
            return .init(id: key, name: name, content: content, enabled: row["enabled"] as? Bool ?? true,
                         conflicts: conflicts, hasReservedID: reserved.contains(id), scriptID: id, row: data)
        }
        let book = body["character_book"] as? Object ?? source.root["character_book"] as? Object
        let entries = book?["entries"] as? [Any] ?? []
        // A target addresses the author's physical row, including gaps between usable entries.
        targets = entries.enumerated().compactMap { index, value in
            guard let row = value as? Object, let content = row["content"] as? String else { return nil }
            let label = row["comment"] as? String ?? row["name"] as? String ?? ""
            return BookTarget(id: index, label: label, content: content,
                              enabled: row["enabled"] as? Bool != false && row["disable"] as? Bool != true)
        }
        guard !scripts.isEmpty || prose != nil else { throw Failure.malformed }
    }

    fileprivate func build(_ selection: Selection, source: Source, original: Data) throws -> Output {
        guard selection.hasChanges else { throw Failure.noSelection }
        guard Set(selection.scripts.keys).isSubset(of: Set(scripts.map(\.id))) else { throw Failure.conflict }
        var additions = [Object](), replacements: [Int: String] = [:]
        var addedScripts = [Script]()
        var chosenIDs = Set<String>(), chosenNames = Set<String>()
        for item in scripts {
            let action = selection.scripts[item.id] ?? .skip
            if action == .skip { continue }
            guard chosenIDs.insert(item.scriptID).inserted, chosenNames.insert(item.name).inserted else {
                throw Failure.conflict
            }
            switch action {
            case .skip: break
            case .append:
                guard item.conflicts.isEmpty, !item.hasReservedID,
                      let row = try JSONSerialization.jsonObject(with: item.row) as? Object else { throw Failure.conflict }
                additions.append(row)
                addedScripts.append(item)
            case let .replaceContent(index):
                guard item.conflicts.contains(where: { $0.id == index }), replacements[index] == nil else {
                    throw Failure.conflict
                }
                replacements[index] = item.content
            }
        }
        var root = source.root
        let nested = root["data"] is Object
        var body = root["data"] as? Object ?? root
        if !replacements.isEmpty || !additions.isEmpty {
            var outer = root["extensions"] as? Object ?? [:]
            var inner = body["extensions"] as? Object ?? [:]
            let old = try Self.editableCopy(inner["tavern_helper"], mirror: nested ? outer["tavern_helper"] : nil)
            var helper = old ?? [:]
            guard helper["scripts"] == nil || helper["scripts"] is [Any] else { throw Failure.incompatible }
            let rows = helper["scripts"] as? [Any] ?? []
            var index = 0
            var patched = Self.patchScripts(rows, replacements: replacements, index: &index)
            guard index == source.card.helperScripts.count else { throw Failure.incompatible }
            for addition in additions { patched.append(addition) }
            helper["scripts"] = patched
            inner["tavern_helper"] = helper
            body["extensions"] = inner
            if nested, outer["tavern_helper"] != nil {
                outer["tavern_helper"] = helper
                root["extensions"] = outer
            }
        }
        var extraEntry = 0
        var updatedText: String?
        if let index = selection.proseTarget {
            guard let prose, let target = targets.first(where: { $0.id == index }),
                  var book = try Self.editableCopy(body["character_book"], mirror: nested ? root["character_book"] : nil),
                  var rows = book["entries"] as? [Any], rows.indices.contains(index),
                  var row = rows[index] as? Object, row["content"] as? String == target.content else { throw Failure.incompatible }
            let separator = target.content.isEmpty ? "" : "\n\n"
            let newText = target.content + separator + prose
            row["content"] = newText
            rows[index] = row
            updatedText = newText
            if target.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { extraEntry = 1 }
            book["entries"] = rows
            body["character_book"] = book
            if nested, root["character_book"] != nil { root["character_book"] = book }
        }
        if nested { root["data"] = body } else { root = body }
        var writer = StoryCardJSONWriter(includeHelper: true)
        var file = try writer.write(source.card.fields, source: (source.card, root))
        try file.prepareImage(original: original, requested: selection.includePNG)
        let verified = try StoryTavernCardParser.sourceDocument(file.data)
        let check = verified.card
        guard check.regexRules == source.card.regexRules, check.worldBookEntries.count == counts.entries + extraEntry,
              check.helperScripts.count == counts.scripts + additions.count,
              check.fields.enabledHelperScripts.isEmpty else { throw Failure.incompatible }
        for (index, prior) in source.card.helperScripts.enumerated() {
            let current = check.helperScripts[index]
            guard current.id == prior.id, current.enabled == prior.enabled,
                  current.content == (replacements[index] ?? prior.content) else { throw Failure.incompatible }
        }
        for (offset, item) in addedScripts.enumerated() {
            let current = check.helperScripts[counts.scripts + offset]
            guard current.id == item.scriptID, current.enabled == item.enabled, current.content == item.content else {
                throw Failure.incompatible
            }
        }
        if let index = selection.proseTarget, let updatedText {
            let verifiedBody = verified.root["data"] as? Object ?? verified.root
            guard let book = verifiedBody["character_book"] as? Object, let rows = book["entries"] as? [Any],
                  rows.indices.contains(index), (rows[index] as? Object)?["content"] as? String == updatedText else {
                throw Failure.incompatible
            }
        }
        return .init(file: file, counts: Counts(check), added: additions.count, replaced: replacements.count,
                     appendedProse: selection.proseTarget != nil, sourceID: sourceID)
    }

    /// A legacy mirror is updated together with the modern field only when they
    /// describe the same data. Unselected branches can remain different.
    private static func editableCopy(_ value: Any?, mirror: Any?) throws -> Object? {
        func object(_ raw: Any?) throws -> Object? {
            guard let raw, !(raw is NSNull) else { return nil }
            guard let row = raw as? Object else { throw Failure.incompatible }
            return row
        }
        let inner = try object(value)
        let outer = try object(mirror)
        if let inner, let outer {
            let first = try JSONSerialization.data(withJSONObject: inner, options: .sortedKeys)
            let second = try JSONSerialization.data(withJSONObject: outer, options: .sortedKeys)
            guard first == second else { throw Failure.divergentCopies }
        }
        return inner ?? outer
    }

    /// Match the parser's depth-first order, including disabled folders and
    /// skipped rows. Never key a replacement by its possibly duplicate name.
    private static func patchScripts(_ rows: [Any], replacements: [Int: String], index: inout Int) -> [Any] {
        var result = rows
        for offset in rows.indices {
            guard var row = rows[offset] as? Object else { continue }
            if let children = row["scripts"] as? [Any] {
                row["scripts"] = patchScripts(children, replacements: replacements, index: &index)
            } else if let children = row["children"] as? [Any] {
                row["children"] = patchScripts(children, replacements: replacements, index: &index)
            } else if let content = row["content"] as? String, !content.isEmpty {
                if let replacement = replacements[index] { row["content"] = replacement }
                index += 1
            }
            result[offset] = row
        }
        return result
    }
}

public extension StoryCharacterCardArchive {
    func inspectPack(cardID: String, at url: URL) throws -> StoryCharacterCardPack {
        try Task.checkCancellation()
        guard url.isFileURL else { throw StoryCharacterCardPack.Failure.unreadable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let html = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw StoryCharacterCardPack.Failure.unreadable
        }
        return try inspectPack(cardID: cardID, html: html)
    }

    func inspectPack(cardID: String, html: Data) throws -> StoryCharacterCardPack {
        try Task.checkCancellation()
        guard let data = try? original(id: cardID) else { throw StoryCharacterCardPack.Failure.changed }
        return try StoryCharacterCardPack(id: cardID, source: StoryTavernCardParser.sourceDocument(data),
            png: data.starts(with: StoryCharacterCardPNG.signature), html: html)
    }

    func buildPack(_ pack: StoryCharacterCardPack, selection: StoryCharacterCardPack.Selection) throws
    -> StoryCharacterCardPack.Output {
        try Task.checkCancellation()
        guard let data = try? original(id: pack.sourceID) else { throw StoryCharacterCardPack.Failure.changed }
        return try pack.build(selection, source: StoryTavernCardParser.sourceDocument(data), original: data)
    }
}
