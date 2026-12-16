import Foundation

public enum StoryTavernPluginFormat: String, Codable, Equatable, Sendable {
    case declarativeSpec
    case tavernHelperScript
    case extensionManifest
    case toolDeclarations
    case rawScript

    /// A file may opt out, but its enabled flag can never supply player consent.
    /// A raw browser script often has no statically mappable rules or tools.
    public func allowsInitialActivation(of spec: StoryDeclarativePluginSpec) -> Bool {
        if (self == .tavernHelperScript || self == .declarativeSpec) && !spec.enabled { return false }
        return spec.scriptSource?.isEmpty == false || !spec.rules.isEmpty || !spec.tools.isEmpty
    }

    public var displayTitle: String {
        switch self {
        case .declarativeSpec: return "声明式插件规则"
        case .tavernHelperScript: return "酒馆助手脚本包 (JS-Slash-Runner)"
        case .extensionManifest: return "SillyTavern 扩展清单"
        case .toolDeclarations: return "酒馆工具声明"
        case .rawScript: return "插件脚本 (.js)"
        }
    }
}

public enum StoryPluginCompatibilityTier: String, Codable, Equatable, Sendable {
    case nativeDeclarative
    case scriptHostCompatible
    case partialWithBrowserNetworkHook
    case browserHostOnly

    public var badgeTitle: String {
        switch self {
        case .nativeDeclarative: return "原生规则"
        case .scriptHostCompatible: return "ST-Host 脚本"
        case .partialWithBrowserNetworkHook: return "网页网络接口"
        case .browserHostOnly: return "浏览器宿主扩展"
        }
    }

    public var detailNote: String {
        switch self {
        case .nativeDeclarative:
            return "声明式规则与工具由原生引擎直接执行。"
        case .scriptHostCompatible:
            return "已识别脚本入口。请在本局核对事件钩子、依赖和面板加载情况。"
        case .partialWithBrowserNetworkHook:
            return "检测到网页网络接口。虚拟桥关闭时，脚本无法通过它处理原生模型请求。"
        case .browserHostOnly:
            return "未提取到可直接运行的原生规则、工具或脚本事件。"
        }
    }

    public func resolvedBadgeTitle(virtualBridgeActive: Bool = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()) -> String {
        if self == .partialWithBrowserNetworkHook && virtualBridgeActive {
            return "网页网络接口 · 虚拟桥已开"
        }
        return badgeTitle
    }

    public func resolvedDetailNote(virtualBridgeActive: Bool = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()) -> String {
        if self == .partialWithBrowserNetworkHook && virtualBridgeActive {
            return "虚拟桥已开启。请从本局运行记录核对脚本加载、依赖和请求修改结果。"
        }
        return detailNote
    }
}

/// Static import preview, not a JS host. Unmapped features are reported alongside usable mappings.
public enum StoryTavernPluginMapper {
    static let scriptLimit = StoryBuffer.maxBytes

    private static let fetchAssignment = try! NSRegularExpression(
        pattern: #"\bfetch\b(?:["']\s*\])?\s*=(?![=>])"#
    )

    static func hasFetchAssignment(_ source: String) -> Bool {
        fetchAssignment.firstMatch(in: source, range: NSRange(location: 0, length: source.utf16.count)) != nil
    }

    public static func requiresBrowserNetworkHook(_ source: String?) -> Bool {
        guard let source, !source.isEmpty else { return false }
        let markers = [
            "window.fetch", "twintailPlugin", "__AR6__", "FETCH_MARKER",
            "CHAT_ENDPOINT", "XMLHttpRequest", "fetch("
        ]
        return markers.contains { source.contains($0) } || hasFetchAssignment(source)
    }

    public static func compatibilityTier(
        for spec: StoryDeclarativePluginSpec,
        unmappedFeatures: [String],
        format: StoryTavernPluginFormat
    ) -> StoryPluginCompatibilityTier {
        let hasScript = spec.scriptSource?.contains(where: { !$0.isWhitespace }) == true
        if format == .declarativeSpec || (!spec.rules.isEmpty && !hasScript) {
            return .nativeDeclarative
        }
        if hasScript {
            let unmappedSet = Set(unmappedFeatures)
            let hasNetworkHook = !unmappedSet.isDisjoint(with: ["fetch", "XMLHttpRequest", "WebSocket"])
                || requiresBrowserNetworkHook(spec.scriptSource)
            return hasNetworkHook ? .partialWithBrowserNetworkHook : .scriptHostCompatible
        }
        if !spec.tools.isEmpty || !spec.rules.isEmpty {
            return .nativeDeclarative
        }
        return .browserHostOnly
    }

    public static func unsupportedHighlights(for mapping: Mapping, tier resolved: StoryPluginCompatibilityTier? = nil) -> [String] {
        var notes: [String] = []
        let tier = resolved ?? compatibilityTier(for: mapping.spec, unmappedFeatures: mapping.unmappedFeatures, format: mapping.format)
        if tier == .partialWithBrowserNetworkHook {
            notes.append("浏览器网络拦截依赖虚拟桥与可用的脚本入口。请以实际请求回执为准。")
        }
        let filtered = mapping.unmappedFeatures.filter {
            !["TavernHelper", "SillyTavern", "eventOn", "eventOnce", "tavern_events",
              "getChatMessages", "setChatMessages", "injectPrompts", "uninjectPrompts",
              "setExtensionPrompt", "getPreset", "setPreset", "getWorldbook",
              "createWorldbookEntries", "updateWorldbookWith", "getVariables",
              "insertOrAssignVariables", "replaceVariables", "updateVariablesWith",
              "getButtonEvent", "appendInexistentScriptButtons", "generateRaw"].contains($0)
        }
        notes.append(contentsOf: filtered.prefix(5))
        return notes
    }

    public struct Mapping: Sendable {
        public let spec: StoryDeclarativePluginSpec
        public let unmappedFeatures: [String]
        public let format: StoryTavernPluginFormat
        public let scriptButtons: [String]
        public let info: String?
        public let helperScriptJSON: String?
        public let helperSummary: StoryTavernHelperSummary?

        public var helperBundle: StoryPluginBundleStorage.Bundle? {
            helperScriptJSON.map { .init(pluginID: spec.id, helperScriptJSON: $0) }
        }

        public init(
            spec: StoryDeclarativePluginSpec,
            unmappedFeatures: [String],
            format: StoryTavernPluginFormat = .rawScript,
            scriptButtons: [String] = [],
            info: String? = nil,
            helperScriptJSON: String? = nil,
            helperSummary: StoryTavernHelperSummary? = nil
        ) {
            self.spec = spec
            self.unmappedFeatures = unmappedFeatures
            self.format = format
            self.scriptButtons = scriptButtons
            self.info = info
            self.helperScriptJSON = helperScriptJSON
            self.helperSummary = helperSummary
        }
    }

    static func isBrowserOnly(_ source: String) -> Bool {
        ["twintailPlugin", "import(", "document.", "window.top", "window.frameElement", "window.XBTasks"].contains { source.contains($0) }
    }

    /// Parse the entire wrapped script as a literal-only grammar. Never evaluate imported source here.
    static func presetHook(_ task: StoryPresetScheduledTask) -> (any StoryNativePlugin)? {
        guard task.autoEnabled, !task.disabled, !task.buttonActivated, task.triggerTiming.lowercased() == "chat_changed" else { return nil }
        let text = task.commands.trimmingCharacters(in: .whitespacesAndNewlines)
        let open = "<<taskjs>>", close = "<</taskjs>>"
        guard text.hasPrefix(open), text.hasSuffix(close), text.utf8.count <= 64 * 1024 else { return nil }
        let body = String(text.dropFirst(open.count).dropLast(close.count))
        guard !isBrowserOnly(body) else { return nil }
        var script = Script(body)
        return try? script.presetHook()
    }

    public static func map(manifestJSON: String?, scriptSource: String, standaloneURL: URL? = nil) -> Mapping {
        var preview = Preview()
        if let manifestJSON {
            if let manifest = Preview.jsonObject(manifestJSON) {
                preview.loadObject(manifest, manifest: true)
            } else {
                preview.issues.insert("invalid manifest")
            }
        }
        guard scriptSource.utf8.count <= scriptLimit else {
            preview.issues.insert("script size limit")
            return preview.finish()
        }
        let source = stripBOM(scriptSource).trimmingCharacters(in: .whitespacesAndNewlines)
        if source.hasPrefix("{"), let object = Preview.jsonObject(source) {
            preview.loadJSONContainer(object, manifest: false)
        } else if source.hasPrefix("["), let array = Preview.jsonArray(source), let first = array.first {
            preview.loadJSONContainer(first, manifest: false)
            if array.count > 1 {
                preview.issues.insert("multiple scripts in json (use importJSON for batch)")
            }
        } else {
            preview.format = manifestJSON != nil ? .extensionManifest : .rawScript
            if manifestJSON == nil { preview.identifyStandalone(source, at: standaloneURL) }
            preview.analyzeScript(source)
        }
        return preview.finish()
    }

    /// Universal SillyTavern plugin JSON importer supporting:
    /// 1) YueJing declarative plugin specs (`id`, `name`, optional `enabled`/`tools`/`rules`)
    /// 2) SillyTavern / JS-Slash-Runner (酒馆助手) exported script JSON (`type: "script"`, `content`, `button`, `data`),
    ///    including single object, batch array `[...]`, or `{ "scripts": [...] }` wrapper
    /// 3) SillyTavern extension `manifest.json` (`js`, `display_name`/`name`, `requires`, `tools`)
    /// 4) SillyTavern tool declaration JSON (`tools: [...]`)
    public static func importJSON(_ data: Data, fallbackName: String = "Tavern Plugin") throws -> [Mapping] {
        guard data.count <= scriptLimit else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "插件文件超过 64 MiB 安全兜底上限。"))
        }
        let rawObject = try JSONSerialization.jsonObject(with: strippingUTF8BOM(data))
        if let dict = rawObject as? [String: Any] {
            if !Preview.isHelper(dict), let wrappedScripts = dict["scripts"] as? [[String: Any]], !wrappedScripts.isEmpty {
                return try wrappedScripts.enumerated().map { idx, item in
                    try mapJSONObject(item, fallbackName: "\(fallbackName) #\(idx + 1)")
                }
            }
            if !Preview.isHelper(dict), dict["prompts"] != nil, dict["prompt_order"] != nil {
                throw StoryTavernJSONImport.Failure.preset
            }
            return [try mapJSONObject(dict, fallbackName: fallbackName)]
        }
        if let array = rawObject as? [[String: Any]], !array.isEmpty {
            return try array.enumerated().map { idx, item in
                try mapJSONObject(item, fallbackName: "\(fallbackName) #\(idx + 1)")
            }
        }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "JSON 顶层不是有效的插件对象或脚本数组。"))
    }

    private static func mapJSONObject(_ object: [String: Any], fallbackName: String) throws -> Mapping {
        try Task.checkCancellation()
        let isScriptExport = Preview.isHelper(object)
        if isScriptExport {
            try StoryTavernHelperSummary.validateControls(object)
        } else if let direct = decodeDeclarativeSpec(object) {
            return Mapping(spec: direct, unmappedFeatures: [], format: .declarativeSpec)
        }

        let isManifest = object["js"] is String
        let hasTools = object["tools"] != nil

        guard isScriptExport || isManifest || hasTools else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "未识别为声明式插件规则、酒馆助手脚本包 (type=script) 或 SillyTavern 扩展清单。"
            ))
        }

        var preview = Preview()
        preview.name = cleanNonEmpty(fallbackName) ?? "Tavern Plugin"
        preview.loadJSONContainer(object, manifest: isManifest)
        return preview.finish()
    }

    private static func decodeDeclarativeSpec(_ input: [String: Any]) -> StoryDeclarativePluginSpec? {
        var object = input
        // Only treat as declarative spec if it carries explicit declarative keys (`rules` or declarative `tools` without script `content`/`js`).
        guard object["content"] == nil, object["js"] == nil,
              (object["rules"] != nil || (object["id"] != nil && object["tools"] != nil)) else {
            return nil
        }
        if object["name"] == nil, let display = object["display_name"] as? String {
            object["name"] = display
        }
        if object["id"] == nil, let name = object["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            object["id"] = "declarative:\(name)"
        }
        if object["enabled"] == nil { object["enabled"] = true }
        if object["tools"] == nil { object["tools"] = [] }
        if object["rules"] == nil { object["rules"] = [] }
        guard let patched = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(StoryDeclarativePluginSpec.self, from: patched)
    }

    private static func stripBOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func strippingUTF8BOM(_ data: Data) -> Data {
        data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
    }

    private static func cleanNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

private typealias Spec = StoryDeclarativePluginSpec

private struct Commands {
    var actions: [Spec.Action] = []
    var readKey: String?
    var isEmpty: Bool { actions.isEmpty && readKey == nil }
}

private struct Preview {
    var explicitID: String?
    var sourceEnabled = true
    var name = "Tavern Plugin"
    var format: StoryTavernPluginFormat = .rawScript
    var capturedScriptSource: String?
    var helperScriptJSON: String?
    var helperSummary: StoryTavernHelperSummary?
    var info: String?
    var scriptButtons: [String] = []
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
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        return (try? JSONSerialization.jsonObject(with: Data(cleaned.utf8))) as? [String: Any]
    }

    static func jsonArray(_ text: String) -> [[String: Any]]? {
        guard text.utf8.count <= StoryTavernPluginMapper.scriptLimit else { return nil }
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        return (try? JSONSerialization.jsonObject(with: Data(cleaned.utf8))) as? [[String: Any]]
    }

    static func isHelper(_ object: [String: Any]) -> Bool {
        (object["type"] as? String)?.lowercased() == "script"
            || (object["content"] is String && (object["export_with"] != nil || object["button"] != nil || object["data"] != nil || object["id"] != nil))
    }

    mutating func loadJSONContainer(_ object: [String: Any], manifest: Bool) {
        if Self.isHelper(object) {
            sourceEnabled = object["enabled"] as? Bool ?? true
            format = .tavernHelperScript
            if let rawID = (object["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
                explicitID = rawID
            }
            if let rawName = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
                name = rawName
            }
            var normalized = object
            // A blank id must not mask the installed identity used by the browser host.
            if let explicitID { normalized["id"] = explicitID }
            else { normalized.removeValue(forKey: "id") }
            helperScriptJSON = StoryTavernHostData.helperJSON(normalized)
            info = object["info"] as? String
            let button = object["button"] as? [String: Any]
            let rows = button?["buttons"] as? [[String: Any]] ?? []
            let buttonEnabled = button?["enabled"] as? Bool
            scriptButtons = StoryTavernHelperSummary.visibleButtons(rows, enabled: buttonEnabled)
            loadObject(object, manifest: false)
            if let content = object["content"] as? String {
                analyzeScript(content)
                let assignsFetch = StoryTavernPluginMapper.hasFetchAssignment(content)
                if assignsFetch { issues.insert("fetch") }
                helperSummary = StoryTavernHelperSummary(
                    enabled: object["enabled"] as? Bool, buttonEnabled: buttonEnabled,
                    buttonCount: rows.count, visibleButtonCount: scriptButtons.count,
                    sourceBytes: content.utf8.count, derivedID: explicitID == nil,
                    assignsFetch: assignsFetch, features: issues
                )
            }
            return
        }

        if manifest || object["js"] is String {
            format = .extensionManifest
            loadObject(object, manifest: true)
            if let jsEntry = (object["js"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !jsEntry.isEmpty {
                issues.insert("external script entry: \(jsEntry)")
            }
            return
        }

        format = .toolDeclarations
        loadObject(object, manifest: false)
    }

    mutating func loadObject(_ object: [String: Any], manifest: Bool) {
        if manifest || name == "Tavern Plugin" {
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
    mutating func identifyStandalone(_ source: String, at url: URL?) {
        // Picker URLs point at temporary copies. A content identity also lets
        // unrelated local files with the same filename coexist. Remote updates
        // follow the original location, never an expiring signature or a commit
        // resolved for just this download.
        if let url, !url.isFileURL, let host = url.host {
            let locator = [url.scheme?.lowercased() ?? "", host.lowercased(),
                           url.port.map(String.init) ?? "", url.path].joined(separator: "\u{0}")
            explicitID = "tavern-remote:" + StoryPluginBundleStorage.pluginDigest(for: locator)
        } else {
            explicitID = "tavern-local:" + StoryPluginBundleStorage.pluginDigest(for: source)
        }
        if let url, url.isFileURL || ["js", "mjs"].contains(url.pathExtension.lowercased()) {
            let title = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { name = title }
        } else {
            name = "独立脚本"
        }
    }

    mutating func analyzeScript(_ source: String) {
        guard source.contains(where: { !$0.isWhitespace }) else { return }
        if capturedScriptSource == nil { capturedScriptSource = source }
        if !Script.mayStartCommand(source, format: format) {
            // A browser bundle that starts outside the literal grammar cannot be a native
            // command. Do not allocate a Swift String for every JS token just to reject it.
            issues.formUnion(Script.browserMarkers(in: source))
            issues.insert("unsupported script syntax")
            return
        }
        var script = Script(source)
        issues.formUnion(script.hostFeatures())
        do {
            var candidate = self
            try script.read(into: &candidate)
            self = candidate
        } catch {
            issues.insert("unsupported script syntax")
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
        let resolvedID: String
        if let explicitID {
            resolvedID = explicitID
        } else if format == .tavernHelperScript, let capturedScriptSource, let helperScriptJSON {
            resolvedID = StoryTavernHelperSummary.identity(source: capturedScriptSource, fields: helperScriptJSON, tools: tools)
        } else {
            resolvedID = "tavern:\(name)"
        }
        let hasRuntimeScript = (format == .tavernHelperScript) && (capturedScriptSource?.isEmpty == false)
        let enabled = sourceEnabled && (!tools.isEmpty || !rules.isEmpty || hasRuntimeScript)
        let spec = Spec(id: resolvedID, name: name, enabled: enabled, tools: tools, rules: rules, scriptSource: capturedScriptSource)
        return .init(
            spec: spec,
            unmappedFeatures: issues.sorted(),
            format: format,
            scriptButtons: scriptButtons,
            info: info,
            helperScriptJSON: helperScriptJSON,
            helperSummary: helperSummary
        )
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

    private static let tavernHostIdentifiers: Set<String> = [
        "SillyTavern", "TavernHelper", "eventOn", "eventOnce", "tavern_events",
        "getChatMessages", "setChatMessages", "createChatMessages", "deleteChatMessages",
        "generateRaw", "injectPrompts", "uninjectPrompts", "setExtensionPrompt",
        "getPreset", "setPreset", "getWorldbook", "createWorldbookEntries", "updateWorldbookWith",
        "getVariables", "insertOrAssignVariables", "replaceVariables", "updateVariablesWith",
        "triggerSlash", "registerMacroLike", "getButtonEvent", "appendInexistentScriptButtons",
        "localStorage", "sessionStorage", "indexedDB", "jQuery", "Vue", "React"
    ]

    static func mayStartCommand(_ source: String, format: StoryTavernPluginFormat) -> Bool {
        let text = source as NSString
        var eligible = true
        lexer.enumerateMatches(in: source, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard let match else { return }
            let token = text.substring(with: match.range)
            if token == ";" || token.hasPrefix("//") || (token.hasPrefix("/*") && token.hasSuffix("*/")) { return }
            // Module entries cannot be literal native commands, including modules
            // supplied by a manifest. Keep the precise token-based dependency
            // report for non-module .js imports (quoted examples and comments).
            if token == "import" || token == "export" {
                eligible = false
            } else if format == .tavernHelperScript {
                eligible = ["registerFunctionTool", "/", "executeSlashCommandsWithOptions", "setVar", "getVar", "return"].contains(token)
            }
            stop.pointee = true
        }
        return eligible
    }

    /// Static hints only. This path never emits callable rules. Keep only fixed API
    /// names; browser bundles may have many identifiers or embedded source strings.
    private static let browserPattern: NSRegularExpression = {
        let symbols = tavernHostIdentifiers.union([
            "eventMakeFirst", "eventMakeLast", "generate_interceptor", "fetch", "XMLHttpRequest",
            "WebSocket", "axios", "ajax", "querySelector", "querySelectorAll", "createElement",
            "appendChild", "addEventListener", "getElementById", "alert", "iframe", "document"
        ]).sorted().joined(separator: "|")
        return try! NSRegularExpression(
            pattern: #"\b(?:(window|document)\s*\.\s*)?("# + symbols + #")\b|/xbgen\b|\$(?=\s*\()"#
        )
    }()

    static func browserMarkers(in source: String) -> Set<String> {
        let text = source as NSString
        var found = Set<String>()
        browserPattern.enumerateMatches(in: source, range: NSRange(location: 0, length: text.length)) { match, _, _ in
            guard let match else { return }
            if match.range(at: 2).location == NSNotFound {
                found.insert(match.range.length == 1 ? "jQuery($)" : "/xbgen")
                return
            }
            let symbol = text.substring(with: match.range(at: 2))
            found.insert(symbol)
            if match.range(at: 1).location != NSNotFound {
                found.insert(text.substring(with: match.range(at: 1)) + "." + symbol)
            }
        }
        return found
    }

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
            let nextTok = (i + 1 < tokens.count) ? tokens[i + 1] : nil
            let nextNext = (i + 2 < tokens.count) ? tokens[i + 2] : nil
            if (t == "document" || t == "window"), nextTok == "." {
                found.insert(t + "." + (nextNext.flatMap { validName($0) ? $0 : nil } ?? ""))
            }
            if ["generate_interceptor", "'generate_interceptor'", "\"generate_interceptor\""].contains(t) {
                found.insert("generate_interceptor")
            }
            if (t == "/" && nextTok == "xbgen") ||
                ((t.first == "'" || t.first == "\"" || t.first == "`") && t.range(of: #"^["'`]\s*/xbgen\b"#, options: .regularExpression) != nil) {
                found.insert("/xbgen")
            }
            if ["fetch", "XMLHttpRequest", "WebSocket", "axios", "ajax"].contains(t), ["(", "."].contains(nextTok ?? "") {
                found.insert(t)
            }
            if ["querySelector", "querySelectorAll", "createElement", "appendChild", "addEventListener", "getElementById"].contains(t),
               nextTok == "(", !(i >= 2 && tokens[i - 1] == "." && ["document", "window"].contains(tokens[i - 2])) {
                found.insert(t)
            }
            let prevTok = i > 0 ? tokens[i - 1] : nil
            let isOptionalChain = (nextTok == "?" && nextNext == ".")
            if Self.tavernHostIdentifiers.contains(t),
               ["(", ".", "["].contains(nextTok ?? "") || isOptionalChain || prevTok == "." {
                found.insert(t)
            }
            if t == "$", nextTok == "(" {
                found.insert("jQuery($)")
            }
        }
        return found
    }

    mutating func presetHook() throws -> LiteralPresetHook {
        var result = LiteralPresetHook()
        while next != nil {
            if take(";") { continue }
            if take("eventOn") {
                try need("(")
                let event: String
                if take("tavern_events") { try need("."); event = try word().lowercased() } else { event = try literal().lowercased() }
                try need(",")
                let function = take("function"); try need("("); try need(")")
                if !function { try need("="); try need(">") }; try need("{")
                guard ["generation_started", "chat_changed", "message_received"].contains(event) else { throw ParseError.unsupported }
                while !take("}") {
                    if take(";") { continue }
                    let action = try presetAction()
                    if event == "message_received" { result.after.append(action) } else { result.before.append(action) }
                }
                try need(")")
            } else { result.before.append(try presetAction()) }
        }
        return result
    }

    mutating func presetAction() throws -> LiteralPresetHook.Action {
        if take("TavernHelper") { try need(".") }
        if take("setVar") {
            try need("("); let key = try literal(); try need(","); let value = try literal(); try need(")")
            guard validName(key) else { throw ParseError.unsupported }
            return .set(key, value)
        }
        try need("injectPrompts"); try need("("); try need("[")
        var texts: [String] = []
        repeat {
            try need("{"); var fields: [String: String] = [:]
            repeat {
                let key = nextIsQuoted ? try literal() : try word(); try need(":")
                guard ["id", "content", "role"].contains(key), fields[key] == nil else { throw ParseError.unsupported }
                fields[key] = try literal()
            } while take(",")
            try need("}")
            guard let text = fields["content"], !text.isEmpty, (fields["role"] ?? "system") == "system" else { throw ParseError.unsupported }
            texts.append(text)
        } while take(",")
        try need("]"); try need(")"); return .notes(texts)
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
            if next == "key", index + 1 < tokens.count && tokens[index + 1] == "=" { index += 2 }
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

private struct LiteralPresetHook: StoryNativePlugin {
    enum Action: Sendable { case set(String, String), notes([String]) }
    var before: [Action] = [], after: [Action] = []
    func beforePromptBuild(_ context: inout StoryPluginContext) { apply(before, to: &context) }
    func afterModelReply(_ narration: String, context: inout StoryPluginContext) { apply(after, to: &context) }
    private func apply(_ actions: [Action], to context: inout StoryPluginContext) {
        for action in actions {
            switch action {
            case let .set(key, value): context.pendingVariables[key] = value
            case let .notes(texts): context.promptNotes += texts
            }
        }
    }
}
