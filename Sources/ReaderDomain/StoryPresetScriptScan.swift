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
    // The projected context has more functions than the global script
    // namespace. Count them only on a recognized context receiver.
    private static let scopedMethods: [String: Dependency] = {
        let groups: [(Dependency, String)] = [
            (.context, "getRequestHeaders saveSettingsDebounced timestampToMoment registerHelper registerDebugFunction"),
            (.context, "registerDataBankScraper ModuleWorkerWrapper writeExtensionField writeExtensionFieldBulk getThumbnailUrl"),
            (.context, "selectCharacterById shouldSendOnEnter isMobile t translate getCurrentLocale addLocaleData getCharacters"),
            (.context, "getOneCharacter getCharacterCardFields getCharacterSource importTags uuidv4 humanizedDateTime"),
            (.context, "unshallowCharacter unshallowGroupMembers getExtensionManifest openThirdPartyExtensionMenu"),
            (.chat, "getCurrentChatId reloadCurrentChat renameChat addOneMessage deleteLastMessage deleteMessage updateChatMetadata"),
            (.chat, "saveChat openCharacterChat openGroupChat saveMetadata sendSystemMessage saveReply appendMediaToMessage"),
            (.chat, "ensureMessageMediaIsArray getMediaDisplay getMediaIndex printMessages clearChat"),
            (.variables, "saveMetadataDebounced"),
            (.prompts, "setExtensionPrompt substituteParams substituteParamsExtended registerMacro unregisterMacro"),
            (.model, "generate sendStreamingRequest sendGenerationRequest stopGeneration getTextTokens getTokenCount"),
            (.model, "getTokenCountAsync getTokenizerModel generateQuietPrompt generateRaw generateRawData getTextGenServer"),
            (.model, "extractMessageFromData getChatCompletionModel ChatCompletionService TextCompletionService"),
            (.model, "ConnectionManagerRequestService parseReasoningFromString getReasoningTemplateByName"),
            (.slash, "SlashCommandParser SlashCommand SlashCommandArgument SlashCommandNamedArgument SlashCommandEnumValue"),
            (.slash, "executeSlashCommandsWithOptions registerSlashCommand executeSlashCommands"),
            (.tools, "registerFunctionTool unregisterFunctionTool isToolCallingSupported canPerformToolCalls ToolManager"),
            (.dom, "activateSendButtons deactivateSendButtons renderExtensionTemplate renderExtensionTemplateAsync callPopup"),
            (.dom, "callGenericPopup showLoader hideLoader messageFormatting Popup updateMessageBlock scrollChatToBottom"),
            (.dom, "scrollOnMediaLoad updateReasoningUI"),
            (.network, "importFromExternalUrl"),
            (.worldBook, "loadWorldInfo saveWorldInfo reloadWorldInfoEditor updateWorldInfoList convertCharacterBook getWorldInfoPrompt"),
            (.worldBook, "getWorldInfoNames"),
            (.preset, "getPresetManager"),
        ]
        var methods = [String: Dependency]()
        for (kind, fields) in groups {
            for key in fields.split(separator: " ") { methods[String(key)] = kind }
        }
        return methods
    }()

    private static let modules: Set<String> = [
        "__stActionLoaderModule", "__stAuthorsNoteModule", "__stChatsModule", "__stConstantsModule", "__stContextModule",
        "__stExtensionsModule", "__stFormatterModule", "__stGroupModule", "__stI18nModule",
        "__stLibModule", "__stLoaderModule", "__stMacrosModule", "__stMutexModule",
        "__stOpenAIModule", "__stPersonaModule", "__stPopupModule", "__stPowerUserModule",
        "__stPresetModule", "__stPromptModule", "__stReasoningModule", "__stRegexModule",
        "__stRequestModule", "__stSSEModule", "__stScriptModule", "__stSlashModule",
        "__stStorageModule", "__stTagsModule", "__stTemplatesModule", "__stTimeModule",
        "__stTokenizersModule", "__stToolsModule", "__stUserModule", "__stUtilsModule",
        "__stVariablesModule", "__stWorldInfoModule",
    ]
    private static let libraries = Set(StoryTavernLibrary.suggestions + [
        "YAML", "jsyaml", "diff_match_patch", "Mvu", "toastr", "Cropper"
    ])
    private static let eventTypes: Set<String> = [
        "APP_INITIALIZED", "APP_READY", "CHARACTER_DELETED", "CHARACTER_DUPLICATED",
        "CHARACTER_EDITED", "CHARACTER_EDITOR_OPENED", "CHARACTER_FIRST_MESSAGE_SELECTED", "CHARACTER_GROUP_OVERLAY_STATE_CHANGE_AFTER",
        "CHARACTER_GROUP_OVERLAY_STATE_CHANGE_BEFORE", "CHARACTER_MANAGEMENT_DROPDOWN", "CHARACTER_MESSAGE_RENDERED", "CHARACTER_PAGE_LOADED",
        "CHARACTER_RENAMED", "CHARACTER_RENAMED_IN_PAST_CHAT", "CHATCOMPLETION_MODEL_CHANGED", "CHATCOMPLETION_SOURCE_CHANGED",
        "CHAT_CHANGED", "CHAT_COMPLETION_PROMPT_READY", "CHAT_COMPLETION_SETTINGS_READY", "CHAT_CREATED",
        "CHAT_DELETED", "CHAT_LOADED", "CHAT_RENAMED", "CONNECTION_PROFILE_CREATED",
        "CONNECTION_PROFILE_DELETED", "CONNECTION_PROFILE_LOADED", "CONNECTION_PROFILE_UPDATED", "EXTENSIONS_FIRST_LOAD",
        "EXTENSION_SETTINGS_LOADED", "EXTRAS_CONNECTED", "FILE_ATTACHMENT_DELETED", "FORCE_SET_BACKGROUND",
        "GENERATE_AFTER_COMBINE_PROMPTS", "GENERATE_AFTER_DATA", "GENERATE_BEFORE_COMBINE_PROMPTS", "GENERATION_AFTER_COMMANDS",
        "GENERATION_ENDED", "GENERATION_STARTED", "GENERATION_STOPPED", "GROUP_CHAT_CREATED",
        "GROUP_CHAT_DELETED", "GROUP_MEMBER_DRAFTED", "GROUP_UPDATED", "GROUP_WRAPPER_FINISHED",
        "GROUP_WRAPPER_STARTED", "IMAGE_SWIPED", "IMPERSONATE_READY", "ITEMIZED_PROMPTS_DELETED",
        "ITEMIZED_PROMPTS_LOADED", "ITEMIZED_PROMPTS_SAVED", "MAIN_API_CHANGED", "MEDIA_ATTACHMENT_DELETED",
        "MESSAGE_DELETED", "MESSAGE_EDITED", "MESSAGE_FILE_EMBEDDED", "MESSAGE_REASONING_DELETED",
        "MESSAGE_REASONING_EDITED", "MESSAGE_RECEIVED", "MESSAGE_SENT", "MESSAGE_SWIPED",
        "MESSAGE_SWIPE_DELETED", "MESSAGE_UPDATED", "MORE_MESSAGES_LOADED", "MOVABLE_PANELS_RESET",
        "OAI_PRESET_CHANGED_AFTER", "OAI_PRESET_CHANGED_BEFORE", "OAI_PRESET_EXPORT_READY", "OAI_PRESET_IMPORT_READY",
        "ONLINE_STATUS_CHANGED", "OPEN_CHARACTER_LIBRARY", "PERSONA_CHANGED", "PERSONA_CREATED",
        "PERSONA_DELETED", "PERSONA_RENAMED", "PERSONA_UPDATED", "PRESET_CHANGED",
        "PRESET_DELETED", "PRESET_RENAMED", "PRESET_RENAMED_BEFORE", "SD_PROMPT_PROCESSING",
        "SECRET_DELETED", "SECRET_EDITED", "SECRET_ROTATED", "SECRET_WRITTEN",
        "SETTINGS_LOADED", "SETTINGS_LOADED_AFTER", "SETTINGS_LOADED_BEFORE", "SETTINGS_UPDATED",
        "SMOOTH_STREAM_TOKEN_RECEIVED", "STREAM_REASONING_DONE", "STREAM_TOKEN_RECEIVED", "TEXT_COMPLETION_SETTINGS_READY",
        "TOOL_CALLS_PERFORMED", "TOOL_CALLS_RENDERED", "TTS_AUDIO_READY", "TTS_JOB_COMPLETE",
        "TTS_JOB_STARTED", "USER_MESSAGE_RENDERED", "WORLDINFO_ENTRIES_LOADED", "WORLDINFO_FORCE_ACTIVATE",
        "WORLDINFO_SCAN_DONE", "WORLDINFO_SETTINGS_UPDATED", "WORLDINFO_UPDATED", "WORLD_INFO_ACTIVATED",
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
                else if scoped, let kind = Self.scopedMethods[name] { family = kind }
                else { family = Self.context[name] ?? Self.helper[name] }
                if let family {
                    dependencies.insert(family)
                    apiNames.insert(name)
                } else if !global && Self.isIdentifier(name) {
                    unmappedCalls.insert((scoped ? "getContext()" : owner) + "." + name)
                }
            }
            if Self.modules.contains(name) { dependencies.insert(.hostModule) }
            if Self.libraries.contains(name), global || owner == "libs" || owner == "__stLibModule", next == "." || call { libraryNames.insert(name); dependencies.insert(.externalLibrary) }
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
