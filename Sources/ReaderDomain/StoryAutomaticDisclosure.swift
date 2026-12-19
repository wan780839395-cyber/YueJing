import Foundation

/// Check the data values, never serialized keys or two strings joined across
/// a JSON boundary. A previously known clause can legitimately recur in a
/// public summary and a newly inferred, still-private offstage event.
struct StoryAutomaticDisclosure {
    private let restricted: Set<String>

    init(_ object: [String: Any], sources: [String]) {
        var privateText = Set<String>()
        var stack: [Any] = [object]
        while let item = stack.popLast() {
            if let rows = item as? [Any] {
                stack.append(contentsOf: rows)
            } else if let row = item as? [String: Any] {
                if !StoryStagePrivacy.visible(row) {
                    privateText.formUnion(Self.strings(in: row, narrativeOnly: true))
                } else {
                    for (key, value) in row {
                        if key == "events" {
                            // Even a letter meant for later delivery is not public yet.
                            privateText.formUnion(Self.strings(in: value, narrativeOnly: true))
                        } else {
                            stack.append(value)
                        }
                    }
                }
            }
        }
        guard !privateText.isEmpty else { restricted = []; return }
        var known: [String] = []
        for source in sources where !source.isEmpty {
            if let json = try? JSONSerialization.jsonObject(with: Data(source.utf8)) {
                known += Self.strings(in: json, narrativeOnly: true).map(Self.key)
            } else {
                known.append(Self.key(source))
            }
        }
        var blocked = Set<String>()
        for text in privateText {
            let parts = text.split(whereSeparator: { $0.isNewline || "。！？!?；;，,.".contains($0) })
            for part in [text] + parts.map(String.init) {
                let key = Self.key(part)
                if !key.isEmpty && !known.contains(where: { $0.contains(key) }) {
                    blocked.insert(key)
                }
            }
        }
        restricted = blocked
    }

    private static let metadata: Set<String> = [
        "id", "planID", "partner", "witnesses", "participants", "missing", "route", "kind",
        "visibility", "可见性", "private", "hidden", "secret", "spoilerGuard", "隐藏", "保密",
        "isKnown", "playerKnows", "publicExcerpt", "玩家已知", "已公开"
    ]

    /// Iterative traversal also keeps a nested response off the Swift call stack.
    static func strings(in root: Any, narrativeOnly: Bool = false) -> [String] {
        var stack = [root], result = [String]()
        while let item = stack.popLast() {
            if let text = item as? String {
                result.append(text)
            } else if let row = item as? [String: Any] {
                for (key, value) in row where !narrativeOnly || !metadata.contains(key) {
                    stack.append(value)
                }
            } else if let items = item as? [Any] {
                stack.append(contentsOf: items)
            }
        }
        return result
    }

    private static func key(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    // A copied lore proposal need not invalidate an independent summary.
    func publicStage(_ section: [String:Any]) -> [String:Any]? {
        guard StoryStagePrivacy.visible(section) else { return nil }
        var result = section
        for key in ["summary", "stateAnchor"] {
            if let value = result[key], !permits(value) { result.removeValue(forKey:key) }
        }
        for key in ["entries", "continuityFacts", "visualUpdates", "alteredCanon", "offstageUpdates"] {
            if let rows = result[key] as? [Any] { result[key] = rows.filter(permits) }
        }
        return result.isEmpty ? nil : result
    }

    func permits(_ value: Any) -> Bool {
        guard !restricted.isEmpty else { return true }
        return !Self.strings(in: value, narrativeOnly: true).contains { text in
            let normalized = Self.key(text)
            return restricted.contains { normalized.contains($0) }
        }
    }
}
