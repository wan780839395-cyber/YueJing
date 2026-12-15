import Foundation

/// Keep a small set of changing scalar exports live after a static import has
/// been projected to the browser. Only the import statement is rewritten.
/// Names in strings, comments, shadowed scopes and object keys are untouched.
enum StoryTavernLiveImport {
    static func named(_ spec: String, from module: String, object: String, prefix: String, digest: String?) -> String? {
        let live: Set<String>
        switch module {
        case "__stScriptModule":
            live = ["this_chid", "name1", "name2", "user_avatar", "online_status", "streamingProcessor", "is_send_press", "isChatSaving"]
        case "__stPersonaModule":
            live = ["user_avatar"]
        case "__stGroupModule":
            live = ["is_group_generating"]
        case "__stAuthorsNoteModule":
            live = ["shouldWIAddPrompt"]
        default: return nil
        }
        guard spec.hasPrefix("{"), spec.hasSuffix("}"), live.contains(where: { spec.contains($0) }) else { return nil }
        func identifier(_ name: String) -> Bool {
            name.range(of: #"^[\p{L}_$][\p{L}\p{N}_$]*$"#, options: .regularExpression) != nil
        }
        var snapshots: [String] = []
        var bindings: [String] = []
        let owner = digest.map { ",'\($0)'" } ?? ""
        for item in spec.dropFirst().dropLast().split(separator: ",") {
            let words = item.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.isEmpty { continue }
            guard words.count == 1 || (words.count == 3 && words[1] == "as"),
                  let key = words.first, let alias = words.last, identifier(key), identifier(alias) else { return nil }
            if live.contains(key) {
                let value = "\(prefix)\(module).\(key)"
                bindings.append("let \(alias) = \(value); \(prefix)__yjWatchHostValue?.('\(key)',()=>{\(alias) = \(value);}\(owner));")
            } else {
                snapshots.append(key == alias ? key : "\(key): \(alias)")
            }
        }
        guard !bindings.isEmpty else { return nil }
        if !snapshots.isEmpty {
            bindings.insert("const {\(snapshots.joined(separator: ","))} = \(object);", at: 0)
        }
        return bindings.joined(separator: "\n")
    }
}
