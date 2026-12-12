import Foundation

/// The wire processor and the native path must not both move the same player message.
/// A browser plan exists only for a required, enabled request hook and its own directives.
struct StoryPresetMarkup: Sendable {
    private struct Directive {
        let text: String
        let name: String
        let isCurrentInput: Bool

        static func read(_ text: String) -> [Self] {
            guard text.contains("<<<") else { return [] }
            let source = text as NSString
            return StoryCatGodMarkup.token.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
                let fields = source.substring(with: match.range(at: 1)).split(separator: ":", maxSplits: 1,
                    omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                let name = fields.first ?? ""
                let input = name == "setlastmessage" && fields.count == 2 && fields[1] == "{{lastusermessage}}"
                return Self(text: source.substring(with: match.range), name: name, isCurrentInput: input)
            }
        }
    }

    private static let requestDirectives: Set<String> = [
        "wistart", "wiend", "historystart", "historyend", "msgstart", "msgend",
        "registerthinkingstep", "registerpart", "deepthink", "internalsummaryrpc"
    ]
    private let retained: Set<Data>
    private let moveInput: Bool

    init(preset: StoryPresetVersion?, entries: [StoryPresetEntry], browserRequired: Bool,
         generationType: StoryGenerationType, hasAction: Bool) {
        let active = entries.filter(\.enabled)
        let inputTurn = hasAction && [.normal, .regenerate, .swipe].contains(generationType)
        let tail = inputTurn ? Self.inputTail(active) : nil
        let tokens = browserRequired ? Self.processorTokens(preset, entries: active, inputTails: [tail].compactMap { $0 }) : []
        retained = tokens
        moveInput = tail.map { !tokens.contains(Data($0.utf8)) } ?? false
    }

    /// Only an entire final system directive following chatHistory can move the action.
    /// An example, a commented instruction or an arbitrary payload cannot replace it.
    private static func inputTail(_ entries: [StoryPresetEntry]) -> String? {
        guard let last = entries.last, last.role == "system", last.slot == nil, !last.isHistory,
              last.injectionPosition == 0, entries.contains(where: \.isHistory) else { return nil }
        let text = last.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = Directive.read(text).first, token.isCurrentInput, token.text == text else { return nil }
        return text
    }

    private static func processorTokens(_ preset: StoryPresetVersion?, entries: [StoryPresetEntry],
                                        inputTails: [String]) -> Set<Data> {
        guard let json = preset?.spresetJSON,
              let hook = StoryTavernHostData.object(json)["FinalRequestProcessing"] as? [String: Any],
              hook["enabled"] as? Bool == true, let script = (hook["script"] as? String)?.lowercased(),
              script.contains("catgodml|") || script.contains(#"catgodml\|"#) else { return [] }
        let declared = requestDirectives.filter { script.contains($0) }
        var result = Set<Data>()
        for entry in entries where entry.enabled && entry.role == "system" && entry.slot == nil && !entry.isHistory {
            for token in Directive.read(entry.content) where declared.contains(token.name) {
                // Only stable control data can be matched verbatim for cleanup on egress.
                guard !token.text.contains("{{"), !token.text.contains(#"\{"#), !token.text.contains(#"\}"#),
                      StoryMacroSyntax.aliasText(token.text) == token.text else { continue }
                result.insert(Data(token.text.utf8))
            }
        }
        if script.contains("setlastmessage"), script.contains("{{lastusermessage}}") {
            for tail in inputTails { result.insert(Data(tail.utf8)) }
        }
        return result
    }

    func template(for entry: StoryPresetEntry) -> String {
        let value = entry.content
        guard !retained.isEmpty, entry.role == "system", value.contains("<<<") else {
            return StoryCatGodMarkup.stripped(value)
        }
        let source = value as NSString, result = NSMutableString(string: value)
        for match in StoryCatGodMarkup.token.matches(in: value, range: NSRange(location: 0, length: source.length)).reversed() {
            let token = source.substring(with: match.range)
            if retained.contains(Data(token.utf8)) {
                // The processor recognizes the literal placeholder. Expanding it here would
                // copy raw input into a system row and bypass the current input's filters.
                result.replaceCharacters(in: match.range, with: token
                    .replacingOccurrences(of: "{{", with: #"\{\{"#)
                    .replacingOccurrences(of: "}}", with: #"\}\}"#))
            } else { result.deleteCharacters(in: match.range) }
        }
        return result as String
    }

    func moveCurrentAction(in messages: inout [StoryModelMessage]) {
        guard moveInput else { return }
        let inputs = messages.indices.filter { messages[$0].role == "user" && messages[$0].sources.contains(.currentInput) }
        guard inputs.count == 1, let index = inputs.first, index != messages.indices.last else { return }
        let row = messages.remove(at: index)
        messages.append(row)
    }

    fileprivate static func wireTokens(for preset: StoryPresetVersion) -> Set<Data> {
        let entries = preset.entries.filter(\.enabled)
        // A conditional entry following the directive may have been inactive when
        // preparing the draft. Consider the possible input tails of those requests.
        var tails = [String]()
        for type in [StoryGenerationType.normal, .regenerate, .swipe] {
            let active = entries.filter { $0.injectionTriggers.isEmpty || $0.injectionTriggers.contains(type.rawValue) }
            if let tail = inputTail(active) { tails.append(tail) }
        }
        return processorTokens(preset, entries: entries, inputTails: tails)
    }
}

public extension StoryPresetVersion {
    /// Final safety net after WebKit interceptors. Only remove exact, declared system
    /// controls from this preset. Leave chat, tools, other protocols and unknown text intact.
    func sanitizeBrowserWireBody(_ data: Data) throws -> Data {
        let tokens = StoryPresetMarkup.wireTokens(for: self)
        guard !tokens.isEmpty, var payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = payload["messages"] as? [[String: Any]] else { return data }

        func clean(_ text: String) -> String? {
            guard text.contains("<<<") else { return nil }
            let source = text as NSString, result = NSMutableString(string: text)
            var changed = false
            for match in StoryCatGodMarkup.token.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
                guard tokens.contains(Data(source.substring(with: match.range).utf8)) else { continue }
                result.deleteCharacters(in: match.range)
                changed = true
            }
            return changed ? result as String : nil
        }
        var changed = false
        let messages = rows.compactMap { row -> [String: Any]? in
            guard row["role"] as? String == "system" else { return row }
            var edited = row
            if let text = row["content"] as? String, let output = clean(text) {
                changed = true
                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                edited["content"] = output
            } else if let parts = row["content"] as? [[String: Any]] {
                let sanitized = parts.compactMap { part -> [String: Any]? in
                    guard part["type"] as? String == "text", let text = part["text"] as? String,
                          let output = clean(text) else { return part }
                    changed = true
                    if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                    var item = part
                    item["text"] = output
                    return item
                }
                if !parts.isEmpty && sanitized.isEmpty { return nil }
                edited["content"] = sanitized
            }
            return edited
        }
        guard changed else { return data }
        payload["messages"] = messages
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}
