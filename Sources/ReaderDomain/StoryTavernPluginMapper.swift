import Foundation

/// Static import preview, not a JS host. Unmapped features are reported alongside usable mappings.
public enum StoryTavernPluginMapper {
    static let scriptLimit = StoryBuffer.maxBytes
    public struct Mapping: Sendable {
        public let spec: StoryDeclarativePluginSpec
        public let unmappedFeatures: [String]
    }

    public static func map(manifestJSON: String?, scriptSource: String) -> Mapping {
        var preview = Preview()
        if let manifestJSON {
            if let manifest = Preview.jsonObject(manifestJSON) { preview.loadObject(manifest, manifest: true) }
            else { preview.issues.insert("invalid manifest") }
        }
        guard scriptSource.utf8.count <= scriptLimit else {
            preview.issues.insert("script size limit"); return preview.finish()
        }
        let source = scriptSource.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.hasPrefix("{"), let object = Preview.jsonObject(source) {
            preview.loadObject(object, manifest: false)
        } else {
            var script = Script(source)
            preview.issues.formUnion(script.hostFeatures())
            do { try script.read(into: &preview) }
            catch { preview.issues.insert("unsupported script syntax") }
        }
        return preview.finish()
    }
}

private typealias Spec = StoryDeclarativePluginSpec

private struct Commands {
    var actions: [Spec.Action] = []
    var readKey: String?
    var isEmpty: Bool { actions.isEmpty && readKey == nil }
}

private struct Preview {
    var name = "Tavern Plugin"
    var tools: [Spec.Tool] = []
    var handlers: [String: Commands] = [:]
    var standalone = Commands()
    var issues = Set<String>()

    mutating func declare(_ tool: Spec.Tool) {
        guard validName(tool.name), !tools.contains(where: { $0.name == tool.name }) else {
            issues.insert("invalid or duplicate tool declaration"); return
        }
        tools.append(tool)
    }

    static func jsonObject(_ text: String) -> [String: Any]? {
        guard text.utf8.count <= StoryTavernPluginMapper.scriptLimit else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    mutating func loadObject(_ object: [String: Any], manifest: Bool) {
        if manifest {
            name = ["display_name", "name"].compactMap { (object[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? name
        }
        if object["generate_interceptor"] != nil { issues.insert("generate_interceptor") }
        for field in ["requires", "dependencies"] where object[field] != nil {
            if (object[field] as? [Any])?.isEmpty != true { issues.insert(field) }
        }
        guard let raw = object["tools"] else { return }
        guard let rows = raw as? [[String: Any]] else { issues.insert("invalid tools block"); return }
        for row in rows {
            guard let name = row["name"] as? String,
                  row["description"] == nil || row["description"] is String,
                  row["arguments"] == nil || row["arguments"] is [String: String] else {
                issues.insert("unsupported tool declaration"); continue
            }
            declare(.init(name: name, description: row["description"] as? String ?? name,
                          arguments: row["arguments"] as? [String: String] ?? [:]))
        }
    }

    mutating func finish() -> StoryTavernPluginMapper.Mapping {
        // A command-only script becomes an explicitly callable tool, never a load-time mutation.
        // With one declaration the command list supplies its body. Never guess among several.
        if !standalone.isEmpty {
            if tools.isEmpty { declare(.init(name: "tavern_variables", description: name, arguments: [:])) }
            if tools.count == 1, let tool = tools.first, handlers[tool.name] == nil { handlers[tool.name] = standalone }
            else { issues.insert("ambiguous command binding") }
        }
        var rules: [Spec.Rule] = []
        for tool in tools {
            guard let body = handlers[tool.name], !body.isEmpty else {
                issues.insert("missing tool handler: \(tool.name)"); continue
            }
            let result = body.readKey.map { [$0: "{{var.\($0)}}"] } ?? [:]
            rules.append(.onToolCall(toolName: tool.name, actions: body.actions, result: result))
        }
        let spec = Spec(id: "tavern:\(name)", name: name, enabled: !tools.isEmpty || !rules.isEmpty, tools: tools, rules: rules)
        return .init(spec: spec, unmappedFeatures: issues.sorted())
    }
}

private func validName(_ text: String) -> Bool {
    text.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil
}

private enum ParseError: Error { case unsupported }

/// Tokenize first so comments and quoted examples cannot become callable rules. Accept only the
/// literal subset below; never search arbitrary callback/control-flow bodies for writes.
private struct Script {
    private static let lexer = try! NSRegularExpression(pattern: #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)|"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'|`(?:\\[\s\S]|[^`\\])*`|[\p{L}\p{N}_$-]+|[^\s]"#)
    let tokens: [String]
    var index = 0
    init(_ source: String) {
        let text = source as NSString
        // Bundled scripts can contain many short tokens. Don't retain a second array of all regex matches.
        var result: [String] = []
        Self.lexer.enumerateMatches(in: source, range: NSRange(location: 0, length: text.length)) { match, _, _ in
            guard let match else { return }
            let token = text.substring(with: match.range)
            if !token.hasPrefix("//") && !(token.hasPrefix("/*") && token.hasSuffix("*/")) { result.append(token) }
        }
        tokens = result
    }
    var next: String? { index < tokens.count ? tokens[index] : nil }
    var nextIsQuoted: Bool { next?.first == "'" || next?.first == "\"" }
    mutating func take(_ text: String) -> Bool {
        guard next == text else { return false }; index += 1; return true
    }
    mutating func need(_ text: String) throws {
        guard take(text) else { throw ParseError.unsupported }
    }
    mutating func literal() throws -> String {
        guard let t = next, t.count >= 2, t.first == "\"" || t.first == "'", t.last == t.first,
              !t.contains("\\"), !t.contains("{{"), !t.contains(where: \.isNewline) else { throw ParseError.unsupported }
        index += 1; return String(t.dropFirst().dropLast())
    }
    mutating func word() throws -> String {
        guard let t = next, validName(t) else { throw ParseError.unsupported }; index += 1; return t
    }

    func hostFeatures() -> Set<String> {
        var found = Set<String>()
        for (i, t) in tokens.enumerated() {
            let after = tokens.dropFirst(i + 1)
            if (t == "document" || t == "window"), after.first == "." {
                found.insert(t + "." + (after.dropFirst().first.flatMap { validName($0) ? $0 : nil } ?? ""))
            }
            if ["generate_interceptor", "'generate_interceptor'", "\"generate_interceptor\""].contains(t) { found.insert("generate_interceptor") }
            if (t == "/" && after.first == "xbgen") ||
                ((t.first == "'" || t.first == "\"" || t.first == "`") && t.range(of: #"^["'`]\s*/xbgen\b"#, options: .regularExpression) != nil) {
                found.insert("/xbgen")
            }
            if ["fetch", "XMLHttpRequest", "WebSocket", "axios", "ajax"].contains(t), ["(", "."].contains(after.first ?? "") { found.insert(t) }
            if ["querySelector", "querySelectorAll", "createElement", "appendChild", "addEventListener", "getElementById"].contains(t),
               after.first == "(", !(i >= 2 && tokens[i - 1] == "." && ["document", "window"].contains(tokens[i - 2])) { found.insert(t) }
        }
        return found
    }

    mutating func read(into preview: inout Preview) throws {
        while next != nil {
            if take(";") { continue }
            if take("registerFunctionTool") { try registration(into: &preview) }
            else { try command(into: &preview.standalone) }
        }
    }

    // registerFunctionTool('name'[, () => {...}]) or ({name, description, action: () => {...}}).
    mutating func registration(into preview: inout Preview) throws {
        try need("(")
        var name: String?, description: String?, body: Commands?
        if take("{") {
            var fields = Set<String>()
            while !take("}") {
                let field = nextIsQuoted ? try literal() : try word()
                guard fields.insert(field).inserted else { throw ParseError.unsupported }
                try need(":")
                switch field {
                case "name": name = try literal()
                case "description": description = try literal()
                case "action": body = try callback()
                default: throw ParseError.unsupported
                }
                if !take(",") { try need("}"); break }
            }
        } else {
            name = try literal()
            if take(",") { body = try callback() }
        }
        try need(")")
        guard let name else { throw ParseError.unsupported }
        preview.declare(.init(name: name, description: description ?? name, arguments: [:]))
        if let body { preview.handlers[name] = body }
    }

    mutating func callback() throws -> Commands {
        _ = take("async"); try need("("); try need(")"); try need("="); try need(">"); try need("{")
        var commands = Commands()
        while !take("}") { if !take(";") { try command(into: &commands) } }
        return commands
    }

    mutating func command(into body: inout Commands) throws {
        guard body.readKey == nil else { throw ParseError.unsupported } // reads return the final staged value
        let key: String, value: String?
        if take("/") {
            let set = take("setvar")
            if !set { try need("getvar") }
            if next == "key", tokens.dropFirst(index + 1).first == "=" { index += 2 }
            key = try word()
            if set { value = nextIsQuoted ? try literal() : try word() } else { value = nil }
        } else if take("executeSlashCommandsWithOptions") {
            try need("("); let source = try literal(); try need(")")
            var command = Script(source)
            guard command.next == "/" else { throw ParseError.unsupported }
            var parsed = body
            try command.command(into: &parsed)
            guard command.next == nil else { throw ParseError.unsupported }
            body = parsed; return
        } else {
            let set = take("setVar")
            if !set { _ = take("return"); try need("getVar") }
            try need("("); key = try literal()
            if set { try need(","); value = try literal() } else { value = nil }
            try need(")")
        }
        guard validName(key) else { throw ParseError.unsupported }
        if let value {
            body.actions.append(.setVariable(key: key, value: value))
        } else { body.readKey = key }
    }
}
