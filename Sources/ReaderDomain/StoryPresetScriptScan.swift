import Foundation

/// Lexical evidence only. No source, URL, quoted argument, model profile, or variable
/// value leaves this scan. Static references do not prove that a branch was reached.
public struct StoryPresetScriptScan: Sendable, Equatable {
    public enum Dependency: String, CaseIterable, Sendable {
        case context, tasks, variables, chat, worldBook, preset, regex, prompts, events, slash, tools, model
        case hostModule, unknownModule, remoteModule, network, pluginService, browserStorage
        case dom, parentFrame, jquery, webkit, externalLibrary, dynamicCode, scriptData
    }

    public internal(set) var dependencies: Set<Dependency> = []
    public internal(set) var apiNames: Set<String> = []
    public internal(set) var eventNames: Set<String> = []
    public internal(set) var unmappedCalls: Set<String> = []
    public internal(set) var libraryNames: Set<String> = []
    public internal(set) var hasIncompleteSyntax = false

    /// The name alone cannot prove that the caller has a live target, the
    /// required scope, or an accepted native write receipt.
    public enum WriteScope: String, CaseIterable, Sendable {
        case selectedPrompts, sessionRegex, chatMetadata
    }

    public var writeScopes: Set<WriteScope> {
        var scopes = Set<WriteScope>()
        if apiNames.contains("savePreset") { scopes.insert(.selectedPrompts) }
        if apiNames.contains("updateTavernRegexesWith") || apiNames.contains("replaceTavernRegexes") {
            scopes.insert(.sessionRegex)
        }
        if apiNames.contains("saveMetadata") { scopes.insert(.chatMetadata) }
        return scopes
    }

    private static let helper: [String: Dependency] = {
        let items: [(Dependency, String)] = [
            (.variables, "getVariables getVariable setVariable getVar setVar replaceVariables updateVariablesWith insertVariables insertOrAssignVariables deleteVariable getGlobalVar setGlobalVar"),
            (.scriptData, "getScriptId getScriptName getScriptTrees replaceScriptTrees"),
            (.events, "eventOn eventOnce eventOff eventEmit eventRemoveListener eventMakeFirst eventMakeLast eventClearEvent getButtonEvent getScriptButtons appendInexistentScriptButtons replaceScriptButtons"),
            (.chat, "getChatMessages getLastMessageId setChatMessages setChatMessage createChatMessages deleteChatMessages saveChat saveMetadata stopGeneration"),
            (.worldBook, "getWorldbook getLorebookEntries getWorldbookNames getGlobalWorldbookNames getCharWorldbookNames getCharLorebooks getChatWorldbookName getLorebookSettings createWorldbookEntries setLorebookEntries replaceWorldbook createWorldbook updateWorldbookWith"),
            (.regex, "getTavernRegexes replaceTavernRegexes updateTavernRegexesWith formatAsTavernRegexedString getRegexedString"),
            (.preset, "getLoadedPresetName getCurrentPresetName getPresetManager getPresetNames getPreset setPreset loadPreset replacePreset updatePresetWith savePreset"),
            (.prompts, "injectPrompts uninjectPrompts setExtensionPrompt substituteParams substitudeMacros substituteMacros substituteParamsExtended registerMacro unregisterMacro"),
            (.model, "generateRaw generate generateQuietPrompt"),
            (.slash, "triggerSlash"),
            (.context, "callGenericPopup getCharacter getCharaFilename getRequestHeaders getChatCompletionModel getCharacterNames getCharData getCurrentCharacterName getTokenCountAsync saveChatConditional getTavernHelperVersion getCurrentChatId")
        ]
        var map = [String: Dependency]()
        for (family, names) in items {
            for name in names.split(separator: " ") { map[String(name)] = family }
        }
        return map
    }()

    private static let context: [String: Dependency] = [
        "getContext": .context, "registerFunctionTool": .tools, "unregisterFunctionTool": .tools,
        "registerSlashCommand": .slash, "executeSlashCommandsWithOptions": .slash, "executeSlashCommands": .slash,
        "saveMetadataDebounced": .variables, "saveSettingsDebounced": .context,
        "renderExtensionTemplate": .dom, "renderExtensionTemplateAsync": .dom
    ]
    private static let modules: Set<String> = [
        "__stScriptModule", "__stOpenAIModule", "__stWorldInfoModule", "__stUtilsModule",
        "__stExtensionsModule", "__stToolsModule", "__stPowerUserModule", "__stSlashModule",
        "__stRegexModule", "__stPopupModule", "__stMacrosModule", "__stLibModule"
    ]
    private static let libraries: Set<String> = [
        "YAML", "yaml", "jsyaml", "React", "Vue", "Mvu", "localforage", "showdown", "lodash", "zod", "marked", "DOMPurify"
    ]
    private static let eventTypes: Set<String> = [
        "APP_READY", "MESSAGE_SENT", "MESSAGE_RECEIVED", "MESSAGE_EDITED", "MESSAGE_DELETED", "MESSAGE_SWIPED",
        "MESSAGE_UPDATED", "USER_MESSAGE_RENDERED", "CHARACTER_MESSAGE_RENDERED", "STREAM_TOKEN_RECEIVED",
        "GENERATION_STARTED", "GENERATION_AFTER_COMMANDS", "GENERATION_ENDED", "GENERATION_STOPPED",
        "CHAT_COMPLETION_PROMPT_READY", "CHAT_COMPLETION_SETTINGS_READY", "CHAT_CHANGED",
        "OAI_PRESET_CHANGED_AFTER", "PRESET_CHANGED", "SETTINGS_UPDATED", "WORLDINFO_UPDATED",
        "WORLDINFO_SETTINGS_UPDATED", "WORLD_INFO_ACTIVATED", "CHARACTER_EDITED", "GENERATE_BEFORE_COMBINE_PROMPTS"
    ]

    private static let lexer = try! NSRegularExpression(pattern:
        #"(?s)//[^\r\n]*|/\*(?:[^*]++|\*(?!/))*(?:\*/|\z)|"(?:\\.|[^"\\]++)*(?:"|\z)|'(?:\\.|[^'\\]++)*(?:'|\z)|\x60(?:\\.|[^\x60\\]++)*(?:\x60|\z)|[a-zA-Z_$][a-zA-Z0-9_$]*|\?\.|[^\s]"#)

    static func analyze(_ source: String, rewriteTaskImports: Bool = false) -> Self {
        var result = Self()
        let text = rewriteTaskImports && source.contains("import")
            ? StoryTavernRemoteInstaller.rewriteHostImports(in: source) : source
        let ns = text as NSString
        var words = [String]()
        Self.lexer.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            let token = ns.substring(with: match.range)
            if token.hasPrefix("//") { return }
            if token.hasPrefix("/*") {
                if !token.hasSuffix("*/") { result.hasIncompleteSyntax = true }
                return
            }
            if let start = token.first, start == "'" || start == "\"" || start == "\u{60}" {
                if token.last != start || token.count < 2 { result.hasIncompleteSyntax = true }
                let body = token.dropFirst().dropLast()
                if start == "\u{60}" && body.contains("$" + "{") { result.dependencies.insert(.dynamicCode) }
                if words.last == "from" || words.last == "import" || words.suffix(2).elementsEqual(["import", "("]) {
                    let remote = body.hasPrefix("https://") || body.hasPrefix("http://") || body.hasPrefix("//")
                    result.dependencies.insert(remote ? .remoteModule : .unknownModule)
                }
                if body.hasPrefix("/api/plugins/") { result.dependencies.insert(.pluginService) }
                if words.last == "[", let dependency = Self.helper[String(body)], words.dropLast().last == "TavernHelper" {
                    result.dependencies.insert(dependency)
                    result.apiNames.insert(String(body))
                }
                words.append("#literal")
            } else {
                words.append(token == "?." ? "." : token)
            }
        }
        result.classify(words)
        return result
    }

    private mutating func classify(_ words: [String]) {
        func token(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        var contexts: Set<String> = []
        for (i, name) in words.enumerated() {
            let owner = token(i-1) == "." ? token(i-2) : ""
            let next = token(i+1)
            let call = next == "(" || (next == "." && token(i+2) == "(")
            let receiver = owner == ")" && token(i-3) == "(" && token(i-4) == "getContext"
            let scoped = contexts.contains(owner) || receiver
            let global = owner.isEmpty || ["window", "parent", "globalThis", "top"].contains(owner)
            if call, name == "savePreset", owner == ")", token(i-3) == "(", token(i-4) == "getPresetManager" {
                dependencies.insert(.preset)
                apiNames.insert(name)
            }
            if name == "getContext", call {
                let pos = owner == "SillyTavern" ? i-2 : i
                if token(pos-1) == "=" { contexts.insert(token(pos-2)) }
            }
            if owner == "tavern_events" || owner == "event_types" || owner == "eventTypes" {
                dependencies.insert(.events)
                if Self.eventTypes.contains(name) { eventNames.insert(name) }
                else if Self.isIdentifier(name) { unmappedCalls.insert(owner + "." + name) }
            }
            if owner == "XBTasks", call {
                if ["list", "find", "setProps", "run", "runTask", "get"].contains(name) {
                    apiNames.insert(owner + "." + name)
                } else if Self.isIdentifier(name) { unmappedCalls.insert(owner + "." + name) }
            }
            if call && (owner == "TavernHelper" || owner == "SillyTavern" || global || scoped), token(i-1) != "function" {
                let family: Dependency?
                if owner == "SillyTavern" { family = name == "getContext" ? .context : nil }
                else if owner == "TavernHelper" { family = Self.helper[name] }
                // This updater is exported only on the helper and window,
                // unlike the explicit replacement in the shared context API.
                else if scoped && name == "updateTavernRegexesWith" { family = nil }
                else { family = Self.context[name] ?? Self.helper[name] }
                if let family {
                    dependencies.insert(family)
                    apiNames.insert(name)
                } else if !global && Self.isIdentifier(name) {
                    unmappedCalls.insert((scoped ? "getContext()" : owner) + "." + name)
                }
            }
            if Self.modules.contains(name) { dependencies.insert(.hostModule) }
            if Self.libraries.contains(name), next == "." || call { libraryNames.insert(name); dependencies.insert(.externalLibrary) }
            if name == "_" && next == "." && global { libraryNames.insert("lodash / _"); dependencies.insert(.externalLibrary) }
            switch name {
            case "XBTasks": dependencies.insert(.tasks)
            case "SillyTavern", "TavernHelper": dependencies.insert(.context)
            case "eventSource", "tavern_events", "event_types": dependencies.insert(.events)
            case "STscript", "stscript": if call { dependencies.insert(.slash) }
            case "document", "MutationObserver", "frameElement": dependencies.insert(.dom)
            case "parent", "top": if global && next == "." { dependencies.insert(.parentFrame) }
            case "webkit", "postMessage": dependencies.insert(.webkit)
            case "jQuery", "$": if next == "." || call { dependencies.insert(.jquery) }
            case "localStorage", "sessionStorage", "indexedDB": dependencies.insert(.browserStorage)
            case "fetch", "XMLHttpRequest", "WebSocket": if call || next == "." { dependencies.insert(.network) }
            case "import": if call && token(i+2) != "#literal" { dependencies.insert(.unknownModule) }
            case "__yjImportHost": dependencies.insert(.unknownModule)
            case "eval", "Function", "AsyncFunction": if call { dependencies.insert(.dynamicCode) }
            default: break
            }
        }
    }

    private static func isIdentifier(_ token: String) -> Bool {
        guard let first = token.first else { return false }
        return first.isLetter || first == "_" || first == "$"
    }
}
