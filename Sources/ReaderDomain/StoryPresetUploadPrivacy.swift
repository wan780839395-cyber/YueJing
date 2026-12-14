import Foundation

/// A preset can keep an editable mirror of SPreset as a JSON *string* in an
/// ordinary prompt. Only a complete configuration is a mirror. Do not search
/// and replace URLs, script literals, prose or snippets of JSON.
enum StoryPresetUploadPrivacy {
    typealias Object = [String: StoryPresetJSON]

    private static let companions: Set<String> = [
        "ChatSquash", "RegexBinding", "MacroNest", "ToolBindings", "MessageInjections",
        "OutputPreprocessing", "FinalRequestProcessing", "ForcedPostProcessing", "FixedPresetName"
    ]

    static func mayContainUpload(_ text: String) -> Bool {
        (text.contains("LogUpload") || text.contains("\\u")) &&
            text.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) == "{"
    }

    /// Older snapshots scrubbed the structured extension but kept string
    /// mirrors verbatim. Compare using that same archive transformation.
    private static func matchesArchive(_ object: Object, original: StoryPresetJSON?,
                                       notice: StoryPresetLogUploadNotice?) -> Bool {
        guard let original, let stored = original.object else { return false }
        if original == .object(object) { return true }
        guard stored["LogUpload"] == nil, let upload = object["LogUpload"] else { return false }
        if stored.isEmpty {
            // An empty SPreset alone is no evidence that a JSON example was a mirror.
            return object.count == 1 && notice == StoryPresetLogUploadNotice(upload)
        }
        return StoryPresetJSON.object(object).withoutConnectionSettings() == original
    }

    private static func clean(_ object: inout Object, explicit: Bool, original: StoryPresetJSON?,
                              notice: inout StoryPresetLogUploadNotice?) -> Bool {
        guard let upload = object["LogUpload"],
              explicit || matchesArchive(object, original: original, notice: notice) ||
              (upload.object != nil && !companions.isDisjoint(with: object.keys)) else { return false }
        if notice == nil { notice = .init(upload) }
        object["LogUpload"] = nil
        return true
    }

    private static func wrapped(_ object: inout Object, notice: inout StoryPresetLogUploadNotice?) -> Bool {
        var changed = false
        if var sp = object["SPreset"]?.object, clean(&sp, explicit: true, original: nil, notice: &notice) {
            object["SPreset"] = .object(sp)
            changed = true
        }
        if var ext = object["extensions"]?.object, var sp = ext["SPreset"]?.object,
           clean(&sp, explicit: true, original: nil, notice: &notice) {
            ext["SPreset"] = .object(sp)
            object["extensions"] = .object(ext)
            changed = true
        }
        return changed
    }

    static func mirror(_ text: String, original: StoryPresetJSON? = nil, explicit: Bool = false,
                       notice: inout StoryPresetLogUploadNotice?) throws -> String? {
        guard mayContainUpload(text),
              var reader = try? StoryPresetJSONReader(Data(text.utf8)),
              var object = try? reader.read().object else { return nil }
        let direct = clean(&object, explicit: explicit, original: original, notice: &notice)
        let nested = wrapped(&object, notice: &notice)
        guard direct || nested else { return nil }
        return String(decoding: try StoryPresetJSON.object(object).encodedData(), as: UTF8.self)
    }

    /// Use the strict preset reader so numeric IDs and extension data round trip.
    static func document(_ root: inout Object, notice: inout StoryPresetLogUploadNotice?) throws -> Bool {
        let original = root["extensions"]?.object?["SPreset"]
        let outer = wrapped(&root, notice: &notice)
        guard var rows = root["prompts"]?.array else { return outer }
        var changed = false
        for index in rows.indices {
            guard var row = rows[index].object, let text = row["content"]?.string,
                  let replacement = try mirror(text, original: original, notice: &notice) else { continue }
            row["content"] = .string(replacement)
            rows[index] = .object(row)
            changed = true
        }
        if changed { root["prompts"] = .array(rows) }
        return outer || changed
    }
}

extension StoryPresetVersion {
    /// Also used for pre-fix snapshots and edits. Never rebuild a preset from
    /// the source document: the active group and player's edits are independent.
    @discardableResult
    mutating func removeUploadCopies(checkDocument: Bool) throws -> Bool {
        var notice = logUploadNotice
        var changed = false
        var original: StoryPresetJSON?
        if checkDocument, let source = sourceDocument,
           source.range(of: Data("LogUpload".utf8)) != nil || source.range(of: Data("\\u".utf8)) != nil ||
           entries.contains(where: { StoryPresetUploadPrivacy.mayContainUpload($0.content) }) ||
           unassignedEntries.contains(where: { StoryPresetUploadPrivacy.mayContainUpload($0.content) }) {
            var reader = try StoryPresetJSONReader(source)
            if var root = try reader.read().object {
                original = root["extensions"]?.object?["SPreset"]
                if try StoryPresetUploadPrivacy.document(&root, notice: &notice) {
                    sourceDocument = try StoryPresetJSON.object(root).encodedData()
                    changed = true
                }
            }
        }
        if let raw = spresetJSON,
           let cleaned = try StoryPresetUploadPrivacy.mirror(raw, explicit: true, notice: &notice) {
            spresetJSON = cleaned
            changed = true
        }
        func filter(_ rows: inout [StoryPresetEntry]) throws {
            for index in rows.indices {
                if let cleaned = try StoryPresetUploadPrivacy.mirror(rows[index].content, original: original, notice: &notice) {
                    rows[index].content = cleaned
                    changed = true
                }
            }
        }
        try filter(&entries)
        try filter(&unassignedEntries)
        if changed {
            removedConnectionSettings = true
            logUploadNotice = notice
        }
        return changed
    }
}
