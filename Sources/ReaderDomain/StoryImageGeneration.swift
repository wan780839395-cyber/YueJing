import Foundation
import Security
import os

/// A request configuration, never a credential or proof of HTTP approval.
public struct StoryImageModelConfiguration: Codable, Equatable, Sendable {
    public let endpoint: URL
    public let model: String
    public var size: String
    public var quality: String?
    public var style: String?

    public init(endpoint: URL, model: String, size: String = "1024x1024", quality: String? = nil, style: String? = nil) {
        self.endpoint = endpoint
        self.model = model
        self.size = size
        self.quality = quality
        self.style = style
    }
}

public enum StoryImageModelVault {
    private static var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "YueJing.ReaderDomain.StoryImageModel.v1",
         kSecAttrAccount as String: "configuration", kSecAttrSynchronizable as String: false]
    }

    /// Reuse the chat vault's literal authority/path validation and local scheme defaults, not its key or approvals.
    public static func normalizedEndpoint(_ input: String) -> String? {
        normalizedEndpoint(input, preserveStoredPath: false)
    }

    // Never move an already-configured POST (or its credential) to a different path.
    fileprivate static func normalizedEndpoint(_ input: String, preserveStoredPath: Bool) -> String? {
        guard let checked = StoryModelVault.normalizedEndpoint(input), var parts = URLComponents(string: checked) else { return nil }
        var path = parts.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        let chat = "/chat/completions"
        // The chat vault also synthesizes that suffix for a bare host or /v1.
        let explicitChat = input.hasSuffix(chat) || input.hasSuffix(chat + "/")
        if !preserveStoredPath && path == "/images/generations" { path = "/v1" + path }
        if !path.hasSuffix("/images/generations") && !(explicitChat && path.hasSuffix(chat)) {
            if path.hasSuffix(chat) { path.removeLast(chat.count) }
            if !path.hasSuffix("/v1") { path += "/v1" }
            path += "/images/generations"
        }
        parts.percentEncodedPath = path
        return parts.string
    }

    struct Record: Codable {
        let configuration: StoryImageModelConfiguration
        let apiKey: String
        let approvedLANEndpoint: String?

        func validated() throws -> StoryImageModelConfiguration {
            let url = configuration.endpoint
            let value = url.absoluteString
            guard url.baseURL == nil, normalizedEndpoint(value, preserveStoredPath: true) == value,
                  url.scheme?.lowercased() == "https" || approvedLANEndpoint?.utf8.elementsEqual(value.utf8) == true
            else { throw StoryModelVaultError.invalidEndpoint }
            guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelVaultError.invalidModel }
            if !apiKey.isEmpty { try StoryModelVault.validateKey(apiKey) }
            return configuration
        }
    }

    static func read() throws -> Record? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: bytes) else { throw StoryModelVaultError.unavailable }
        return record
    }

    private struct Metadata { let configuration: StoryImageModelConfiguration?, hasKey: Bool }
    private final class ConfigCache: @unchecked Sendable { var value: Metadata? }
    private static let cacheLock = NSLock()
    private static let configCache = ConfigCache()
    private static func metadata() throws -> Metadata {
        try cacheLock.withLock {
            if let cached = configCache.value { return cached }
            let record = try read()
            let value = Metadata(configuration: try record?.validated(), hasKey: record?.apiKey.isEmpty == false)
            configCache.value = value
            return value
        }
    }
    public static func load() throws -> StoryImageModelConfiguration? { try metadata().configuration }
    public static func hasSavedKey() -> Bool { (try? metadata().hasKey) == true }

    public static func sameOrigin(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = StoryModelVault.normalizedEndpoint(lhs).flatMap(URL.init(string:)),
              let right = StoryModelVault.normalizedEndpoint(rhs).flatMap(URL.init(string:)) else { return false }
        return left.scheme?.lowercased() == right.scheme?.lowercased() &&
            left.host?.lowercased() == right.host?.lowercased() && left.port == right.port
    }

    static func existingKey(sameOriginAs endpoint: URL) throws -> String? {
        guard let record = try read(), !record.apiKey.isEmpty,
              sameOrigin(record.configuration.endpoint.absoluteString, endpoint.absoluteString) else { return nil }
        _ = try record.validated()
        return record.apiKey
    }

    public static func saveReusingChatKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil,
                                          size: String = "1024x1024") throws {
        guard let chat = try StoryModelVault.read(), !chat.apiKey.isEmpty else { throw StoryModelVaultError.invalidKey }
        let source = try chat.validated().endpoint
        guard let target = normalizedEndpoint(endpoint), sameOrigin(source.absoluteString, target) else {
            throw StoryModelVaultError.configurationChanged
        }
        try save(endpoint: endpoint, model: model, apiKey: chat.apiKey, approvedLANEndpoint: approvedLANEndpoint, size: size)
    }

    public static func save(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String? = nil, size: String = "1024x1024") throws {
        guard let value = normalizedEndpoint(endpoint), let url = URL(string: value) else { throw StoryModelVaultError.invalidEndpoint }
        let record = Record(configuration: .init(endpoint: url, model: model, size: size), apiKey: apiKey,
                            approvedLANEndpoint: url.scheme == "http" ? approvedLANEndpoint : nil)
        _ = try record.validated()
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(record),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        try cacheLock.withLock {
            let query = identity as CFDictionary
            var status = SecItemUpdate(query, values as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(identity.merging(values) { _, new in new } as CFDictionary, nil)
                if status == errSecDuplicateItem { status = SecItemUpdate(query, values as CFDictionary) }
            }
            guard status == errSecSuccess else { throw StoryModelVaultError.unavailable }
            configCache.value = nil
        }
        StoryModelVault.notifyConfigurationChange()
        NotificationCenter.default.post(name: StoryImageRuntimeSettings.didChange, object: nil)
    }

    public static func saveKeepingKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil, size: String = "1024x1024") throws {
        guard let record = try read() else { throw StoryModelVaultError.configurationChanged }
        let key = try retainedKey(for: endpoint, record: record)
        try save(endpoint: endpoint, model: model, apiKey: key, approvedLANEndpoint: approvedLANEndpoint, size: size)
    }

    static func retainedKey(for endpoint: String, record: Record) throws -> String {
        guard let value = normalizedEndpoint(endpoint), sameOrigin(try record.validated().endpoint.absoluteString, value)
        else { throw StoryModelVaultError.configurationChanged }
        return record.apiKey
    }

    public static func clear() throws {
        try cacheLock.withLock {
            let status = SecItemDelete(identity as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw StoryModelVaultError.unavailable }
            configCache.value = nil
        }
        StoryModelVault.notifyConfigurationChange()
        NotificationCenter.default.post(name: StoryImageRuntimeSettings.didChange, object: nil)
    }

    fileprivate static func credential(for configuration: StoryImageModelConfiguration) throws -> String {
        guard let record = try read() else { throw StoryModelVaultError.configurationChanged }
        let saved = try record.validated()
        guard configuration.endpoint.baseURL == nil,
              configuration.endpoint.absoluteString.utf8.elementsEqual(saved.endpoint.absoluteString.utf8),
              configuration.model.utf8.elementsEqual(saved.model.utf8) else { throw StoryModelVaultError.configurationChanged }
        return record.apiKey
    }
}

public enum StoryImageSegment: Equatable, Sendable {
    case text(String), imagePrompt(String)
}

public enum StoryImageTagParser {
    // Escape delimiters in tool-produced tags so arbitrary prompt text round-trips.
    static func tag(for prompt: String) -> String {
        let escaped = prompt.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[img: \(escaped)]"
    }

    /// Memory and page rendering must agree on escaped and nested brackets.
    static func readPrompt(in text: String, from start: String.Index) -> (end: String.Index, prompt: String)? {
        var cursor = start, depth = 1
        var prompt = ""
        while cursor < text.endIndex {
            let ch = text[cursor]
            text.formIndex(after: &cursor)
            if ch == "\\", cursor < text.endIndex, "\\[]".contains(text[cursor]) {
                prompt.append(text[cursor])
                text.formIndex(after: &cursor)
                continue
            }
            if ch == "[" { depth += 1 }
            if ch == "]" {
                depth -= 1
                if depth == 0 { return (cursor, prompt) }
            }
            prompt.append(ch)
        }
        return nil
    }

    /// A dangling tag is still a private instruction, not prose for speech,
    /// plain-text export or the embedding service.
    static func removingPrompts(from text: String) -> String {
        var cursor = text.startIndex
        var result = ""
        forEachMarker(in: text) { range, _ in
            result.append(contentsOf: text[cursor..<range.lowerBound])
            cursor = range.upperBound
        }
        if cursor == text.startIndex { return text }
        result.append(contentsOf: text[cursor...])
        return result
    }

    public static func split(_ text: String) -> [StoryImageSegment] {
        split(text, onPrompt: { _, _ in })
    }

    /// Shield valid `[img: ...]` tags while third-party preset display regexes run so
    /// tag-cleanup rules cannot accidentally strip YueJing's inline illustration markers.
    public static func preservingTags(in text: String, _ transform: (String) -> String) -> String {
        guard text.range(of: "[img:", options: .caseInsensitive) != nil else { return transform(text) }
        var shielded = ""
        var cursor = text.startIndex
        var placeholders: [(token: String, raw: String)] = []
        forEachMarker(in: text) { range, raw in
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let token = "\u{E000}YJIMG\(placeholders.count)\u{E001}"
            shielded.append(contentsOf: text[cursor..<range.lowerBound])
            shielded.append(token)
            placeholders.append((token, String(text[range])))
            cursor = range.upperBound
        }
        guard !placeholders.isEmpty else { return transform(text) }
        shielded.append(contentsOf: text[cursor...])
        var output = transform(shielded)
        for item in placeholders {
            output = output.replacingOccurrences(of: item.token, with: item.raw, options: .literal)
        }
        return output
    }

    /// Keep the exact source location and unwrapped prompt for callers that
    /// verify a shot. A marker in page data never consumes an ordinal.
    static func split(_ text: String, onPrompt: (Range<String.Index>, String) -> Void) -> [StoryImageSegment] {
        var segments: [StoryImageSegment] = []
        var prose = text.startIndex
        forEachMarker(in: text) { range, raw in
            guard let prompt = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else { return }
            onPrompt(range, prompt)
            if prose < range.lowerBound { segments.append(.text(String(text[prose..<range.lowerBound]))) }
            segments.append(.imagePrompt(StoryInlineImageGuidance.visiblePrompt(prompt)))
            prose = range.upperBound
        }
        if prose < text.endIndex { segments.append(.text(String(text[prose...]))) }
        return segments
    }

    private static func forEachMarker(in text: String, _ visit: (Range<String.Index>, String?) -> Void) {
        guard text.range(of: "[img:", options: .caseInsensitive) != nil else { return }
        var cursor = text.startIndex
        let hasMarkup = text.contains("<")
        var markers = StoryFrontendBlockParser.ImageMarkerCursor()
        while let open = hasMarkup ? markers.next(in: text, from: cursor)
            : text.range(of: "[img:", options: .caseInsensitive, range: cursor..<text.endIndex) {
            // Keep incomplete input for display but never read a partial
            // prompt aloud. Page source is skipped before looking for ']'.
            guard let tag = readPrompt(in: text, from: open.upperBound) else {
                visit(open.lowerBound..<text.endIndex, nil)
                break
            }
            cursor = tag.end
            visit(open.lowerBound..<cursor, tag.prompt)
        }
    }
}

public struct StoryImagePromptRequest: Equatable, Sendable {
    public var prompt: String
    public var referenceImagePaths: [String]
    public var referenceImageData: [Data]

    public init(prompt: String, referenceImagePaths: [String] = [], referenceImageData: [Data] = []) {
        self.prompt = prompt
        self.referenceImagePaths = referenceImagePaths
        self.referenceImageData = referenceImageData
    }
}

public struct StoryImageReferenceReceipt: Codable, Equatable, Sendable {
    public let requested: Int
    /// Number attached to the first submission, including an explicitly rejected submission.
    public let sent: Int
    /// The endpoint returned an image to a request containing references. It may still ignore them.
    public let accepted: Bool
    public let rejectedStatus: Int?
    public var summary: String {
        if requested == 0 { return "纯文字绘制，未发送参考图。" }
        if let rejectedStatus {
            return "已发送 \(sent) 张参考图，接口拒绝（HTTP \(rejectedStatus)），经允许后改用纯文字绘制。"
        }
        return accepted ? "已发送 \(sent) 张参考图，接口返回图片。实际参考效果需看成图。"
                        : "已发送 \(sent) 张参考图，未确认生效。"
    }
}

public struct StoryImageDelivery: Sendable {
    public let imageData: Data
    public let referenceReceipt: StoryImageReferenceReceipt
    public let submittedPrompt: String
}

public enum StoryImageGenerator {
    /// Injected transports receive credential-free requests. Only the built-in transport reads the image key for the POST.
    public typealias Fetch = @Sendable (URLRequest) async throws -> Data

    // An injected transport still goes through admission and the image
    // limiter. Keep its receipts and budget separate from real requests.
    typealias Queues = (scheduler: StoryTaskScheduler, limiter: StoryImageGenerationLimiter)
    @TaskLocal static var transportQueues: Queues?

    // Keep the original function type (including trailing-closure and function-reference clients).
    public static func generate(prompt: String, configuration: StoryImageModelConfiguration, fetch: Fetch?) async throws -> Data {
        try await generate(prompt: prompt, configuration: configuration, onQueueStateChange: nil, fetch: fetch)
    }

    public static func generate(prompt: String, configuration: StoryImageModelConfiguration,
                                onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                fetch: Fetch? = nil) async throws -> Data {
        if let fetch {
            return try await perform(prompt: prompt, configuration: configuration, fetch: fetch, save: { $0.imageData })
        }
        return try await StoryImageGenerationLimiter.shared.run(onQueueStateChange: onQueueStateChange) {
            try await perform(prompt: prompt, configuration: configuration, fetch: nil, save: { $0.imageData })
        }
    }

    public static func loadReferenceImageData(from paths: [String]) -> [Data] {
        paths.compactMap { path in
            guard !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else { return nil }
            return data
        }
    }

    public static func generate(request: StoryImagePromptRequest, configuration: StoryImageModelConfiguration, fetch: Fetch? = nil) async throws -> Data {
        try await generate(prompt: request.prompt, referenceImagePaths: request.referenceImagePaths, referenceImageData: request.referenceImageData, configuration: configuration, fetch: fetch)
    }

    public static func generate(prompt: String, referenceImagePaths: [String], referenceImageData: [Data], configuration: StoryImageModelConfiguration, fetch: Fetch? = nil) async throws -> Data {
        try await generate(prompt: prompt, referenceImagePaths: referenceImagePaths, referenceImageData: referenceImageData,
                           configuration: configuration, onQueueStateChange: nil, fetch: fetch)
    }

    public static func generate(prompt: String, referenceImagePaths: [String], referenceImageData: [Data],
                                configuration: StoryImageModelConfiguration,
                                onQueueStateChange: (@Sendable (Bool) async -> Void)?, fetch: Fetch? = nil) async throws -> Data {
        try await generateDetailed(prompt: prompt, referenceImagePaths: referenceImagePaths,
                                   referenceImageData: referenceImageData, configuration: configuration,
                                   onQueueStateChange: onQueueStateChange, fetch: fetch).imageData
    }

    /// Ordered references are all inline data first, then local paths. Never compact, truncate,
    /// or deduplicate here: each label and position encodes a different purpose in the scene.
    public static func generateDetailed(prompt: String, referenceImagePaths: [String], referenceImageData: [Data],
                                        configuration: StoryImageModelConfiguration,
                                        onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                        allowTextFallback: Bool = false, referenceLabels: [String] = [],
                                        automatic: Bool = false, sessionID: UUID? = nil, turn: Int? = nil,
                                        admissionCheck: (@Sendable () throws -> Void)? = nil,
                                        sourceCheck: (@Sendable () async throws -> Void)? = nil,
                                        preflight: (@Sendable () throws -> Void)? = nil,
                                        fetch: Fetch? = nil) async throws -> StoryImageDelivery {
        let operation: @Sendable () async throws -> StoryImageDelivery = {
            try Task.checkCancellation()
            guard !automatic || StoryImageRuntimeSettings.autoGenerateEnabled() else { throw CancellationError() }
            let requested = referenceImageData.count + referenceImagePaths.count
            guard referenceLabels.isEmpty || referenceLabels.count == requested else { throw StoryPortraitIssue.mismatchedLabels }
            return try await perform(prompt: prompt, configuration: configuration, fetch: fetch,
                                     referenceImageData: referenceImageData, referenceImagePaths: referenceImagePaths,
                                     labels: referenceLabels, allowTextFallback: allowTextFallback,
                                     automatic: automatic, sessionID: sessionID, turn: turn,
                                     onQueueStateChange: onQueueStateChange,
                                     admissionCheck: admissionCheck ?? preflight, sourceCheck: sourceCheck, beforeSend: preflight, save: { $0 })
        }
        if fetch != nil || sessionID != nil { return try await operation() }
        return try await StoryImageGenerationLimiter.shared.run(onQueueStateChange: onQueueStateChange, operation)
    }

    public static func portraitConfiguration(for configuration: StoryImageModelConfiguration) -> StoryImageModelConfiguration {
        let size = configuration.size.trimmingCharacters(in: .whitespacesAndNewlines)
        let sides = size.lowercased().split(whereSeparator: { $0 == "x" || $0 == "×" })
        let square = sides.count == 2 && Int(sides[0]).map { $0 > 0 && $0 == Int(sides[1]) } == true
        guard size.isEmpty || square else { return configuration }
        var portrait = configuration; portrait.size = "768x1024"
        return portrait
    }

    public static func characterPortraitPrompt(for sheet: StoryCharacterVisualSheet, stylePrompt: String,
                                              profile: StoryCharacterProfile? = nil, stylePreset: StoryImageStylePreset? = nil,
                                              method: StoryPortraitMethod = .redesign, styling: String = "",
                                              direction: String = "",
                                              language: StoryIllustrationPromptLanguage? = nil,
                                              defaults: UserDefaults = .standard) -> String {
        guard sheet.dossier.isKnown else { return "" }
        let effectiveLanguage = language ?? StoryInlineImageGuidance.promptLanguage(defaults: defaults)
        let identity = sheet.portraitIdentity(profile: profile, restyling: method == .restyle)
        let custom = direction.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleContext = sheet.portraitRoleContext(profile: profile, restyling: method == .restyle)
        let styleTokens = (stylePreset != nil && stylePreset?.id != "style-reference")
            ? (stylePreset?.effectiveTokens(for: effectiveLanguage) ?? "") : ""
        switch effectiveLanguage {
        case .chinese:
            var parts: [String]
            if custom.isEmpty {
                parts = [
                    "85mm 平视半身定妆照，人物为「\(sheet.name)」，微侧身四分之三角度，眼神灵动有神、仪态优雅松弛，面部清晰无遮挡，双手自然舒展。",
                    "竖构图 3:4 虚构角色概念美术定妆卡（画幅比例 3:4），美术馆级插画设定与电影服化肖像质感，严格忠实角色原定外貌与服饰剪裁。",
                    "柔和立体主光与侧逆轮廓光勾勒精致五官、雕塑感体态线条与发丝光泽，织物与饰品材质纹理细腻自然，背景简洁虚化烘托角色魅力与世界观氛围，画面雅致无文字水印。"
                ]
            } else {
                parts = [
                    "竖构图 3:4 虚构角色概念定妆照，人物为「\(sheet.name)」，严格保留原定外貌穿搭与电影级美术肖像质感。",
                    "以下自定义指导仅用于构图、神态、姿势、背景与光影：\(custom)"
                ]
            }
            func add(_ label: String, _ value: String) {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { parts.append(label + "：" + text) }
            }
            parts.append("画面仅绘单人主体。以下已确认的人物资料优先于职业、备注、画风和服饰推测。")
            add("性别", identity.gender)
            add("年龄", identity.age)
            add("外貌年龄", sheet.dossier.apparentAge)
            add("种族", identity.species)
            add("外貌与发饰", identity.appearance)
            if method == .restyle {
                add("本次限定换装/发型/妆容", styling)
            } else {
                add("常驻服饰", sheet.outfitTokens)
            }
            add("随身器物", sheet.weaponAndPropsTokens)
            add("世界观背景", stylePrompt)
            add("画风表现", styleTokens)
            add("角色气质与身份参考", roleContext)
            return parts.joined(separator: "\n")
        case .english:
            var parts: [String]
            if custom.isEmpty {
                parts = ["85mm eye-level waist-up fictional character concept portrait of \(sheet.name), graceful three-quarter poise, expressive captivating gaze, face clearly visible, relaxed natural hands.",
                             "Vertical 3:4 fine character design portrait card (aspect ratio 3:4), museum-grade editorial and theatrical costume-design aesthetic faithfully preserving canonical appearance and tailoring.",
                             "Soft sculptural key light across the face and luminous hair strands with a delicate rim light along the shoulder; tactile fabrics, chiaroscuro depth, atmospheric bokeh, clean composition free of text or watermarks."]
            } else {
                parts = ["Vertical 3:4 fictional character concept portrait of \(sheet.name). Faithfully preserve canonical appearance with refined cinematic artistry.",
                         "Use this direction only for framing, expression, pose, background and lighting. \(custom)"]
            }
            func add(_ label: String, _ value: String) {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { parts.append(label + ": " + text) }
            }
            parts.append("One subject. Treat the following declared identity as authoritative over occupation, notes, style and clothing.")
            add("Gender", identity.gender)
            add("Age", identity.age)
            add("Apparent age", sheet.dossier.apparentAge)
            add("Species", identity.species)
            add("Face and hair", identity.appearance)
            if method == .restyle {
                add("New outfit, hair or makeup for this portrait only", styling)
            } else {
                add("Clothing", sheet.outfitTokens)
            }
            add("Visible prop", sheet.weaponAndPropsTokens)
            add("Setting", stylePrompt)
            add("Rendering", styleTokens)
            add("Profile role context", roleContext)
            return parts.joined(separator: " ")
        }
    }

    // UserDefaults is documented as thread-safe but not Sendable. This handle is read only
    // and all compound portrait mutations are serialized by StoryCharacterVisualStore.
    private struct PortraitPreferences: @unchecked Sendable { let value: UserDefaults }

    public static func generateCharacterPortrait(for sheet: StoryCharacterVisualSheet, stylePrompt: String, configuration: StoryImageModelConfiguration,
                                                sessionID: UUID, effectiveTurnIndex: Int, directory: URL, defaults: UserDefaults = .standard,
                                                profile: StoryCharacterProfile? = nil, stylePreset: StoryImageStylePreset? = nil, automatic: Bool = false,
                                                method: StoryPortraitMethod = .redesign, styling: String = "", asCandidate: Bool = false,
                                                allowTextFallback: Bool = false, allowSizeFallback: Bool = false,
                                                onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                                onSubmission: (@Sendable () async -> Void)? = nil,
                                                sourceCheck: (@Sendable () async throws -> Void)? = nil,
                                                trace: StoryRequestTrace? = nil,
                                                fetch: Fetch? = nil) async throws -> (imageData: Data, savedPath: String, updatedSheet: StoryCharacterVisualSheet) {
        trace?.step(.portraitPrepare)
        try Task.checkCancellation()
        if automatic && (!StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID, defaults: defaults) ||
                         profile?.pureTavernPreference == true || method != .redesign) {
            throw CancellationError()
        }
        guard method != .legacy, method != .upload, sheet.portraitCandidate == nil else { throw StoryPortraitIssue.stale }
        let wasStored = try StoryCharacterVisualStore.beginPortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset, automatic: automatic, defaults: defaults)
        defer { StoryCharacterVisualStore.endPortrait(sheet, sessionID: sessionID) }
        let language = StoryInlineImageGuidance.promptLanguage(defaults: defaults)
        let prompt = characterPortraitPrompt(for: sheet, stylePrompt: stylePrompt, profile: profile,
                                             stylePreset: stylePreset, method: method, styling: styling,
                                             direction: StoryWorldSettings.load(defaults: defaults).portraitPrompt,
                                             language: language, defaults: defaults)
        let portrait = portraitConfiguration(for: configuration)
        let preferences = PortraitPreferences(value: defaults)
        let checkReferences: @Sendable () throws -> Void = {
            if method.usesReference && !StoryInlineImageGuidance.sendReferenceImages(defaults: preferences.value) {
                throw StoryPortraitIssue.referencesDisabled
            }
        }
        do {
            try checkReferences()
            var paths: [String] = []
            if method.usesReference {
                guard let path = sheet.portraitReferencePath else { throw StoryPortraitIssue.missing }
                paths = [path]
            }
            let useOldSize = !automatic && allowSizeFallback && !sheet.isFirstPortraitForNewBody &&
                paths.isEmpty && portrait.size != configuration.size
            let label = language == .chinese
                ? "仅保持「\(sheet.name)」的面部五官特征与神韵比例，其余妆造、服饰与构图严格服从本次文字描述。"
                : "Preserve \(sheet.name)'s facial identity and proportions only. Follow the written design for the current look."
            return try await perform(prompt: prompt, configuration: portrait, fetch: fetch, referenceImagePaths: paths,
                                     fallbackSize: useOldSize ? configuration.size : nil, labels: paths.isEmpty ? [] : [label],
                                     allowTextFallback: !automatic && allowTextFallback, automatic: automatic,
                                     sessionID: sessionID, turn: effectiveTurnIndex, portrait: true,
                                     onQueueStateChange: onQueueStateChange, onSubmission: onSubmission,
                                     admissionCheck: {
                try checkReferences()
                try StoryCharacterVisualStore.checkPortraitAdmission(sheet, sessionID: sessionID, profile: profile,
                                                                     stylePreset: stylePreset, wasStored: wasStored,
                                                                     automatic: automatic, defaults: preferences.value)
            }, sourceCheck: sourceCheck, beforeSend: {
                try checkReferences()
                try StoryCharacterVisualStore.willSendPortrait(sheet, sessionID: sessionID, profile: profile,
                                                              stylePreset: stylePreset, wasStored: wasStored, automatic: automatic,
                                                              turn: effectiveTurnIndex, defaults: preferences.value)
            }, portraitTrace: trace, save: { delivery in
                trace?.step(.portraitOwner)
                try Task.checkCancellation()
                try await sourceCheck?()
                return try publishPortrait(delivery.imageData, sheet: sheet, sessionID: sessionID, turn: effectiveTurnIndex,
                                           directory: directory, defaults: preferences.value, profile: profile, stylePreset: stylePreset,
                                           wasStored: wasStored, method: method, prompt: delivery.submittedPrompt,
                                           receipt: delivery.referenceReceipt, asCandidate: asCandidate, automatic: automatic, trace: trace)
            })
        } catch {
            if wasStored {
                StoryCharacterVisualStore.failPortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset,
                                                       turn: effectiveTurnIndex, method: method, prompt: prompt, styling: styling,
                                                       error: error, defaults: defaults)
            }
            throw error
        }
    }

    public static func importPortraitCandidate(data: Data, sheet: StoryCharacterVisualSheet, sessionID: UUID, turn: Int,
                                               directory: URL = StoryPortraitFiles.directory,
                                               defaults: UserDefaults = .standard) async throws -> StoryCharacterVisualSheet {
        try Task.checkCancellation()
        guard sheet.portraitCandidate == nil else { throw StoryPortraitIssue.stale }
        let stored = try StoryCharacterVisualStore.beginPortrait(sheet, sessionID: sessionID, profile: nil, stylePreset: nil,
                                                                automatic: false, defaults: defaults)
        defer { StoryCharacterVisualStore.endPortrait(sheet, sessionID: sessionID) }
        return try publishPortrait(data, sheet: sheet, sessionID: sessionID, turn: turn, directory: directory,
                                   defaults: defaults, profile: nil, stylePreset: nil, wasStored: stored,
                                   method: .upload, prompt: nil, receipt: nil, asCandidate: true).updatedSheet
    }

    private static func publishPortrait(_ data: Data, sheet: StoryCharacterVisualSheet, sessionID: UUID, turn: Int,
                                        directory: URL, defaults: UserDefaults, profile: StoryCharacterProfile?,
                                        stylePreset: StoryImageStylePreset?, wasStored: Bool, method: StoryPortraitMethod,
                                        prompt: String?, receipt: StoryImageReferenceReceipt?, asCandidate: Bool, automatic: Bool = false,
                                        trace: StoryRequestTrace? = nil) throws
        -> (imageData: Data, savedPath: String, updatedSheet: StoryCharacterVisualSheet) {
        guard StoryPortraitFiles.isImage(data) else { throw StoryPortraitIssue.invalidImage }
        trace?.step(.portraitFile)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Immutable filenames: a new portrait must never overwrite an earlier fork's image.
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(imageFormat(data))
        try data.write(to: url, options: .atomic)
        do {
            trace?.step(.portraitLink)
            let updated = try StoryCharacterVisualStore.finishPortrait(sheet, sessionID: sessionID, profile: profile,
                                                                      stylePreset: stylePreset, wasStored: wasStored,
                                                                      path: url.path, turn: turn, method: method, prompt: prompt,
                                                                      receipt: receipt, asCandidate: asCandidate, automatic: automatic, defaults: defaults)
            return (data, url.path, updated)
        } catch {
            try? FileManager.default.removeItem(at: url) // Only our unpublished UUID-named file.
            throw error
        }
    }

    private static func imageFormat(_ data: Data) -> String {
        if data.starts(with: [0xff, 0xd8]) { return "jpeg" }
        if data.starts(with: "GIF".utf8) { return "gif" }
        if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WEBP".utf8) { return "webp" }
        return "png"
    }

    /// A probe never writes to the vault or implicitly borrows the chat credential.
    static func probe(_ configuration: StoryImageModelConfiguration, apiKey: String, approval: String?) async throws {
        try await StoryImageGenerationLimiter.shared.run {
            let key = apiKey.isEmpty ? try StoryImageModelVault.existingKey(sameOriginAs: configuration.endpoint) ?? "" : apiKey
            let temporary = StoryImageModelVault.Record(configuration: configuration, apiKey: key, approvedLANEndpoint: approval)
            _ = try temporary.validated()
            _ = try await perform(prompt: "a simple warm lantern on a wooden desk", configuration: configuration,
                                  fetch: nil, probeKey: key, save: { $0 })
        }
    }

    /// Pause at the session scheduler first. A paused story must leave the image
    /// slots available to other stories and to explicit manual requests.
    static func submitImage<Output: Sendable>(sessionID: UUID, turn: Int?, portrait: Bool, automatic: Bool,
                            scheduler: StoryTaskScheduler = .shared, limiter: StoryImageGenerationLimiter = .shared,
                            onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                            admissionCheck: (@Sendable () async throws -> Void)? = nil,
                            save: @Sendable (Data) async throws -> Output,
                            operation: @escaping @Sendable () async throws -> Data) async throws -> Output {
        // Release the image slot after download. Keep the task receipt open
        // until the writer has associated this specific image with its owner.
        try await scheduler.runPersisting(portrait ? .portrait : .illustration, sessionID: sessionID,
                                          turn: turn, automatic: automatic, admissionCheck: admissionCheck,
                                          operation: {
            try await limiter.run(onQueueStateChange: onQueueStateChange, operation)
        }, save: { (try await save($0), nil) })
    }

    /// Only a rejected generation POST can authorize a second attempt.
    /// Never reinterpret a failed download or a bad response as a generation refusal.
    private enum AuthorizedFallback: Error { case text(Int), originalSize, jsonReferenceImages }

    /// Derive the standard OpenAI `/images/edits` URL from an `/images/generations` endpoint,
    /// preserving scheme, host, port, path prefix, and query parameters.
    static func editsEndpoint(for endpoint: URL) -> URL? {
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        let suffix = "/images/generations"
        guard parts.percentEncodedPath.hasSuffix(suffix) else { return nil }
        parts.percentEncodedPath = String(parts.percentEncodedPath.dropLast(suffix.count)) + "/images/edits"
        return parts.url
    }

    /// Encode a standard OpenAI `POST /v1/images/edits` multipart/form-data payload using `image[]`
    /// binary parts so `gpt-image-*` and OpenAI-compatible proxies actually consume reference images.
    static func multipartEditsBody(boundary: String, model: String, prompt: String,
                                   size: String, quality: String?, images: [Data]) -> Data {
        var data = Data()
        func appendTextField(_ name: String, _ value: String) {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            data.append(Data("\(value)\r\n".utf8))
        }
        appendTextField("model", model)
        appendTextField("prompt", prompt)
        appendTextField("size", size)
        if let quality = quality?.trimmingCharacters(in: .whitespacesAndNewlines), !quality.isEmpty {
            appendTextField("quality", quality)
        }
        for (index, image) in images.enumerated() {
            let ext = imageFormat(image)
            let mime = ext == "jpeg" ? "image/jpeg" : "image/\(ext)"
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"image[]\"; filename=\"reference-\(index + 1).\(ext)\"\r\n".utf8))
            data.append(Data("Content-Type: \(mime)\r\n\r\n".utf8))
            data.append(image)
            data.append(Data("\r\n".utf8))
        }
        data.append(Data("--\(boundary)--\r\n".utf8))
        return data
    }

    static func generateImageWithFallback(
        prompt: String,
        configuration: StoryImageModelConfiguration,
        fallbackRoutes: [StoryModelVault.FallbackImageRoute],
        allow400Fallback: Bool = true,
        allowArtistic400Retry: Bool = false,
        language: StoryIllustrationPromptLanguage = .chinese,
        referenceImageData: [Data] = [],
        fetch: Fetch?
    ) async throws -> StoryImageDelivery {
        try await perform(
            prompt: prompt,
            configuration: configuration,
            fetch: fetch,
            referenceImageData: referenceImageData,
            fallbackRoutes: fallbackRoutes,
            allow400Fallback: allow400Fallback,
            allowArtistic400Retry: allowArtistic400Retry,
            promptLanguage: language,
            save: { $0 }
        )
    }

    private static func perform<Output: Sendable>(prompt: String, configuration: StoryImageModelConfiguration,
                                fetch: Fetch?, probeKey: String? = nil, referenceImageData: [Data] = [],
                                referenceImagePaths: [String] = [], fallbackSize: String? = nil,
                                labels: [String] = [], allowTextFallback: Bool = false, automatic: Bool = false,
                                sessionID: UUID? = nil, turn: Int? = nil, portrait: Bool = false,
                                onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                onSubmission: (@Sendable () async -> Void)? = nil,
                                admissionCheck: (@Sendable () throws -> Void)? = nil,
                                sourceCheck: (@Sendable () async throws -> Void)? = nil,
                                beforeSend: (@Sendable () throws -> Void)? = nil,
                                portraitTrace: StoryRequestTrace? = nil,
                                fallbackRoutes: [StoryModelVault.FallbackImageRoute]? = nil,
                                allow400Fallback: Bool? = nil,
                                allowArtistic400Retry: Bool? = nil,
                                promptLanguage: StoryIllustrationPromptLanguage? = nil,
                                save: @escaping @Sendable (StoryImageDelivery) async throws -> Output) async throws -> Output {
        do {
            return try await performSingle(
                prompt: prompt, configuration: configuration, fetch: fetch, probeKey: probeKey,
                routeKeyOverride: nil, referenceImageData: referenceImageData,
                referenceImagePaths: referenceImagePaths, fallbackSize: fallbackSize,
                labels: labels, allowTextFallback: allowTextFallback, automatic: automatic,
                sessionID: sessionID, turn: turn, portrait: portrait,
                onQueueStateChange: onQueueStateChange, onSubmission: onSubmission,
                admissionCheck: admissionCheck, sourceCheck: sourceCheck,
                beforeSend: beforeSend, portraitTrace: portraitTrace, save: save
            )
        } catch {
            // Connection probes never switch away from the tested endpoint.
            guard probeKey == nil else { throw error }
            try Task.checkCancellation()
            var lastError: Error = error
            let use400Fallback = allow400Fallback ?? StoryModelFallbackRouting.imageFallbackOn400()
            if StoryModelFallbackRouting.shouldFallbackImage(error, allow400: use400Fallback) {
                let backups = fallbackRoutes ?? (fetch == nil ? StoryModelVault.loadFallbackImageRoutes(excluding: configuration) : [])
                for route in backups {
                    try Task.checkCancellation()
                    do {
                        let output = try await performSingle(
                            prompt: prompt, configuration: route.configuration, fetch: fetch, probeKey: nil,
                            routeKeyOverride: route.apiKey, referenceImageData: referenceImageData,
                            referenceImagePaths: referenceImagePaths, fallbackSize: fallbackSize,
                            labels: labels, allowTextFallback: allowTextFallback, automatic: automatic,
                            sessionID: sessionID, turn: turn, portrait: portrait,
                            onQueueStateChange: onQueueStateChange, onSubmission: onSubmission,
                            admissionCheck: admissionCheck, sourceCheck: sourceCheck,
                            beforeSend: beforeSend, portraitTrace: portraitTrace, save: save
                        )
                        StoryModelFallbackRouting.notifySwitch(role: .image, profileName: route.name, model: route.configuration.model)
                        return output
                    } catch {
                        lastError = error
                        if !StoryModelFallbackRouting.shouldFallbackImage(error, allow400: use400Fallback) {
                            throw error
                        }
                    }
                }
            }
            // Zero-OOC artistic-reframing retry (once) for non-portrait illustrations blocked with HTTP 400.
            let isHTTP400: Bool = {
                if case StoryModelTransportError.http(400) = lastError { return true }
                if case StoryPortraitIssue.rejected(400) = lastError { return true }
                return false
            }()
            let shouldReframe = allowArtistic400Retry ?? (fetch == nil ? StoryModelFallbackRouting.imageArtisticRetryOn400() : false)
            if !portrait && isHTTP400 && shouldReframe && !StoryModelFallbackRouting.isArtisticallyReframed(prompt) {
                try Task.checkCancellation()
                let lang = promptLanguage ?? StoryInlineImageGuidance.promptLanguage()
                let reframed = StoryModelFallbackRouting.artisticReframedPrompt(prompt, language: lang)
                return try await performSingle(
                    prompt: reframed, configuration: configuration, fetch: fetch, probeKey: nil,
                    routeKeyOverride: nil, referenceImageData: referenceImageData,
                    referenceImagePaths: referenceImagePaths, fallbackSize: fallbackSize,
                    labels: labels, allowTextFallback: allowTextFallback, automatic: automatic,
                    sessionID: sessionID, turn: turn, portrait: portrait,
                    onQueueStateChange: onQueueStateChange, onSubmission: onSubmission,
                    admissionCheck: admissionCheck, sourceCheck: sourceCheck,
                    beforeSend: beforeSend, portraitTrace: portraitTrace, save: save
                )
            }
            throw lastError
        }
    }

    private static func performSingle<Output: Sendable>(prompt: String, configuration: StoryImageModelConfiguration,
                                fetch: Fetch?, probeKey: String? = nil, routeKeyOverride: String? = nil,
                                referenceImageData: [Data] = [],
                                referenceImagePaths: [String] = [], fallbackSize: String? = nil,
                                labels: [String] = [], allowTextFallback: Bool = false, automatic: Bool = false,
                                sessionID: UUID? = nil, turn: Int? = nil, portrait: Bool = false,
                                onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                onSubmission: (@Sendable () async -> Void)? = nil,
                                admissionCheck: (@Sendable () throws -> Void)? = nil,
                                sourceCheck: (@Sendable () async throws -> Void)? = nil,
                                beforeSend: (@Sendable () throws -> Void)? = nil,
                                portraitTrace: StoryRequestTrace? = nil,
                                save: @escaping @Sendable (StoryImageDelivery) async throws -> Output) async throws -> Output {
        try Task.checkCancellation()
        let endpoint = configuration.endpoint
        guard endpoint.baseURL == nil, StoryImageModelVault.normalizedEndpoint(endpoint.absoluteString, preserveStoredPath: true) == endpoint.absoluteString
        else { throw StoryModelVaultError.invalidEndpoint }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelTransportError.malformed }
        let needsApproval = endpoint.scheme?.lowercased() == "http"
        let send: Fetch = fetch ?? { request in
            try await networkFetch(request, classifyMismatch: probeKey != nil && request.httpMethod == "POST",
                                   trace: request.httpMethod == "POST" ? portraitTrace : nil)
        }
        let requested = referenceImageData.count + referenceImagePaths.count
        let chat = endpoint.path.hasSuffix("/chat/completions")
        func post(attach: Bool, size: String, rejectedStatus: Int? = nil, useMultipartEdits: Bool = true) async throws -> Output {
            let work: @Sendable () async throws -> Data = {
                await onSubmission?()
                try Task.checkCancellation()
                if automatic && !portrait && !StoryImageRuntimeSettings.autoGenerateEnabled() { throw CancellationError() }
                // Load files only after both queues. Waiting jobs must neither retain
                // base64 copies of large images nor upload a since-deleted local photo.
                let images = attach ? referenceImageData + loadReferenceImageData(from: referenceImagePaths) : []
                guard !attach || (images.count == requested &&
                    images.allSatisfy({ !$0.isEmpty && (!portrait || StoryPortraitFiles.isImage($0)) })) else {
                    throw StoryPortraitIssue.missing
                }
                let editsURL = (!chat && attach && !images.isEmpty && useMultipartEdits) ? editsEndpoint(for: endpoint) : nil
                let targetURL = editsURL ?? endpoint
                let contentType: String
                let bytes: Data
                if editsURL != nil {
                    let boundary = "YueJingBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
                    contentType = "multipart/form-data; boundary=\(boundary)"
                    let fullPrompt = ([prompt] + images.indices.map(label)).joined(separator: "\n")
                    bytes = multipartEditsBody(boundary: boundary, model: configuration.model, prompt: fullPrompt,
                                               size: size, quality: configuration.quality, images: images)
                } else {
                    contentType = "application/json"
                    bytes = try body(including: images, size: size)
                }
                try await sourceCheck?()
                try Task.checkCancellation()
                // A queued job must not keep using a credential after a configuration change.
                let key = try routeKeyOverride ?? probeKey ?? (fetch == nil || needsApproval ? StoryImageModelVault.credential(for: configuration) : "")
                var request = StoryModelSessionPolicy.request(to: targetURL, key: fetch == nil ? key : "")
                request.timeoutInterval = 120
                request.httpMethod = "POST"
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
                request.httpBody = bytes
                try beforeSend?()
                if automatic && !portrait && !StoryImageRuntimeSettings.autoGenerateEnabled() { throw CancellationError() }
                let response: Data
                portraitTrace?.dispatched()
                do { response = try await send(request) }
                catch StoryModelTransportError.http(let status) where editsURL != nil && [404, 405, 501].contains(status) {
                    throw AuthorizedFallback.jsonReferenceImages
                } catch StoryModelTransportError.http(let status) where attach && [400, 413, 415, 422].contains(status) {
                    guard allowTextFallback else { throw StoryPortraitIssue.rejected(status) }
                    throw AuthorizedFallback.text(status)
                } catch StoryModelTransportError.http(let status)
                    where !chat && requested == 0 && fallbackSize != nil && fallbackSize != size && [400, 422].contains(status) {
                    throw AuthorizedFallback.originalSize
                }
                try Task.checkCancellation()
                portraitTrace?.imageResponse()
                let image = try await decodeImage(response, endpoint: targetURL, chat: chat, probing: probeKey != nil,
                                                  send: send, trace: portraitTrace)
                guard !portrait || StoryPortraitFiles.isImage(image) else { throw StoryPortraitIssue.invalidImage }
                return image
            }
            @Sendable func persist(_ image: Data) async throws -> Output {
                try Task.checkCancellation()
                let receipt = StoryImageReferenceReceipt(requested: requested, sent: requested,
                                                         accepted: requested > 0 && rejectedStatus == nil,
                                                         rejectedStatus: rejectedStatus)
                let submitted = attach ? ([prompt] + (0..<requested).map(label)).joined(separator: "\n") : prompt
                return try await save(StoryImageDelivery(imageData: image, referenceReceipt: receipt, submittedPrompt: submitted))
            }
            guard let sessionID else { return try await persist(work()) }
            let queues: Queues
            if fetch == nil { queues = (.shared, .shared) }
            else { queues = transportQueues ?? (StoryTaskScheduler(policy: .init()), StoryImageGenerationLimiter()) }
            return try await submitImage(sessionID: sessionID, turn: turn, portrait: portrait, automatic: automatic,
                                         scheduler: queues.scheduler, limiter: queues.limiter,
                                         onQueueStateChange: onQueueStateChange, admissionCheck: {
                if automatic && !portrait && !StoryImageRuntimeSettings.autoGenerateEnabled() { throw CancellationError() }
                try await sourceCheck?()
                try admissionCheck?()
            }, save: persist, operation: work)
        }
        @Sendable func label(_ index: Int) -> String {
            if labels.indices.contains(index) { return "Reference #\(index + 1): \(labels[index])" }
            return "Reference #\(index + 1) belongs to subject \(index + 1). Use facial identity only. Follow the current scene for clothes, hair, pose, camera and setting."
        }
        @Sendable func body(including images: [Data], size: String) throws -> Data {
            let urls = images.map { "data:image/\(imageFormat($0));base64,\($0.base64EncodedString())" }
            var json: [String: Any] = ["model": configuration.model]
            if chat {
                var content: Any = prompt
                if !urls.isEmpty {
                    var parts: [[String: Any]] = [["type": "text", "text": prompt]]
                    for (index, url) in urls.enumerated() {
                        parts.append(["type": "text", "text": label(index)])
                        parts.append(["type": "image_url", "image_url": ["url": url]])
                    }
                    content = parts
                }
                json["messages"] = [["role": "user", "content": content]]
                json["stream"] = false
            } else {
                json["prompt"] = ([prompt] + urls.indices.map(label)).joined(separator: "\n")
                json["size"] = size
                json["quality"] = configuration.quality
                json["style"] = configuration.style
                if !urls.isEmpty { json["reference_images"] = urls }
            }
            return try JSONSerialization.data(withJSONObject: json)
        }
        do {
            do { return try await post(attach: requested > 0, size: configuration.size) }
            catch AuthorizedFallback.jsonReferenceImages {
                try Task.checkCancellation()
                return try await post(attach: true, size: configuration.size, useMultipartEdits: false)
            }
        } catch AuthorizedFallback.text(let status) {
            try Task.checkCancellation()
            return try await post(attach: false, size: configuration.size, rejectedStatus: status)
        } catch AuthorizedFallback.originalSize {
            try Task.checkCancellation()
            return try await post(attach: false, size: fallbackSize ?? configuration.size)
        }
    }

    /// Keep the image slot and the original task alive through the provider's
    /// download, so a missing CDN asset cannot show up as a successful drawing.
    private static func decodeImage(_ response: Data, endpoint: URL, chat: Bool, probing: Bool, send: Fetch, trace: StoryRequestTrace?) async throws -> Data {
        let item: Item
        if chat {
            guard let extracted = chatImage(in: response) else { throw StoryModelTransportError.malformed }
            item = extracted
        } else {
            struct Result: Decodable { let data: [Item] }
            guard let result = try? JSONDecoder().decode(Result.self, from: response), let first = result.data.first
            else { throw StoryModelTransportError.malformed }
            item = first
        }
        if let encoded = item.b64_json {
            let compact = encoded.filter { !$0.isWhitespace }
            if let image = Data(base64Encoded: compact, options: .ignoreUnknownCharacters), !image.isEmpty {
                return image
            }
        }
        guard let url = item.url, !(url.host ?? "").isEmpty, url.user == nil, url.password == nil,
              url.scheme?.lowercased() == "https" || (!chat && endpoint.scheme?.lowercased() == "http" && url.absoluteString == endpoint.absoluteString)
        else { throw StoryModelTransportError.malformed }
        // A URL response is a separate GET (often a signed CDN URL), never a replay of the authorized POST.
        trace?.step(.portraitDownload)
        var download = StoryModelSessionPolicy.request(to: url, key: "")
        download.timeoutInterval = 120
        let image: Data
        do { image = try await send(download) }
        catch StoryModelTransportError.http(404) where probing {
            // The generation POST succeeded. A missing CDN asset is not a missing generation route.
            throw ProbeDownloadError.notFound
        }
        try Task.checkCancellation()
        guard !image.isEmpty else { throw StoryModelTransportError.malformed }
        return image
    }

    private struct Item: Decodable { let b64_json: String?; let url: URL? }

    private static func chatImage(in data: Data) -> Item? {
        typealias Object = [String: Any]
        guard let result = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              let choices = result["choices"] as? [Any], let choice = choices.first as? Object,
              let message = choice["message"] as? Object else { return nil }

        func reference(_ value: String) -> Item? {
            let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let header = raw.range(of: #"^data:image/[\w.+-]+;base64,"#, options: [.regularExpression, .caseInsensitive]) {
                return Item(b64_json: String(raw[header.upperBound...]), url: nil)
            }
            guard raw.lowercased().hasPrefix("https://"), !raw.contains(where: { $0.isWhitespace }), let url = URL(string: raw) else { return nil }
            return Item(b64_json: nil, url: url)
        }
        func fromText(_ text: String) -> Item? {
            let pattern = #"!\[[^\]]*\]\(\s*(data:image/[^;)\s]+;base64,[A-Za-z0-9+/=\s]+|https://[^\s)]+)\s*\)"#
            if let match = (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text) { return reference(String(text[range])) }
            if let direct = reference(text) { return direct }
            // Preserve providers that embed a contiguous URI in unmarked prose.
            if let range = text.range(of: #"data:image/[\w.+-]+;base64,[A-Za-z0-9+/]+=*"#, options: [.regularExpression, .caseInsensitive]) {
                return reference(String(text[range]))
            }
            return nil
        }
        for field in ["images", "content"] {
            guard let value = message[field] else { continue }
            for block in (value as? [Any]) ?? [value] {
                if let raw = block as? String, let image = fromText(raw) { return image }
                guard let object = block as? Object else { continue }
                if let encoded = object["b64_json"] as? String ?? (object["inline_data"] as? Object)?["data"] as? String,
                   !encoded.isEmpty { return Item(b64_json: encoded, url: nil) }
                if let text = object["text"] as? String, let image = fromText(text) { return image }
                if let raw = (object["image_url"] as? Object)?["url"] as? String ?? object["image_url"] as? String ?? object["url"] as? String,
                   let image = reference(raw) { return image }
            }
        }
        return nil
    }

    private static func networkFetch(_ request: URLRequest, classifyMismatch: Bool, trace: StoryRequestTrace?) async throws -> Data {
        let netRequest: URLRequest = {
            var updated = request
            // Give real image endpoints up to 300s per request inside the 600s operation deadline so slower
            // models (e.g. gpt-image) do not drop at 120s while the backend is still finishing the image.
            updated.timeoutInterval = max(300, updated.timeoutInterval)
            return updated
        }()
        do {
            return try await StoryModelSessionPolicy.withDeadline(seconds: 600) {
                let (bytes, response) = try await StoryModelSessionPolicy.bytes(for: netRequest)
                if let http = response as? HTTPURLResponse { trace?.received(http.statusCode) }
                let task = bytes.task
                defer { task.cancel() }
                return try await withTaskCancellationHandler {
                    try await readImage(bytes, response: response, probeEndpoint: classifyMismatch ? netRequest.url : nil)
                } onCancel: { task.cancel() }
            }
        } catch let error as StoryModelTransportError { throw error }
        catch let error as ProbeMismatch { throw error }
        catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw StoryModelConnectionError(error)
        }
    }

    enum ProbeMismatch: Error { case chatRequired, standardRequired }
    enum ProbeDownloadError: Error { case notFound }

    /// Only return a typed signal; never attach provider text to an error or report.
    static func probeMismatch(status: Int, endpoint: URL, body: Data) -> ProbeMismatch? {
        guard status == 400 else { return nil }
        let diagnostic: String
        if let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            let fields = json["error"] as? [String: Any] ?? json
            diagnostic = ["message", "detail", "error"].compactMap { fields[$0] as? String }.joined(separator: "\n")
        } else { diagnostic = String(decoding: body, as: UTF8.self) }
        let text = diagnostic.lowercased()
        let chat = endpoint.path.hasSuffix("/chat/completions")
        let route = chat ? "/chat/completions" : "/images/generations"
        let path = "(?:/v1)?" + route
        let pattern = #"(?:(?:model|模型)[^\n]*?(?:not supported|unsupported)\s+(?:on|by|for|at|with)\s+(?:the\s+)?|^not supported on\s+)"# + path
            + "|" + path + #"[^.\n]*(?:does not support|doesn't support|不支持)[^.\n]*(?:model|模型)"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return chat ? .standardRequired : .chatRequired
    }

    private static func readImage(_ bytes: URLSession.AsyncBytes, response: URLResponse, probeEndpoint: URL?) async throws -> Data {
        guard let http = response as? HTTPURLResponse else { throw StoryModelTransportError.malformed }
        let classify = http.statusCode == 400 && probeEndpoint != nil
        guard classify || (200..<300).contains(http.statusCode) else { throw StoryModelTransportError.http(http.statusCode) }
        var data = Data()
        guard response.expectedContentLength <= Int64(StoryBuffer.maxBytes) else { throw StoryModelTransportError.responseTooLarge }
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < StoryBuffer.maxBytes else { throw StoryModelTransportError.responseTooLarge }
            data.append(byte)
        }
        if classify, let probeEndpoint {
            if let mismatch = probeMismatch(status: http.statusCode, endpoint: probeEndpoint, body: data) { throw mismatch }
            throw StoryModelTransportError.http(http.statusCode)
        }
        return data
    }
}

public actor StoryImageGenerationLimiter {
    public static let shared = StoryImageGenerationLimiter(maxConcurrent: StoryImageRuntimeSettings.maxConcurrent())
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
        let notification: Task<Void, Never>?
        var ready: Bool
    }
    private var queue: [Waiter] = []
    private var active = 0
    private var limit: Int

    public init(maxConcurrent: Int = 2) { limit = max(1, maxConcurrent) }
    public func setLimit(_ newLimit: Int) { limit = max(1, newLimit); admit() }
    public func currentLimit() -> Int { limit }
    public func activeCount() -> Int { active }
    public func waitingCount() -> Int { queue.count }

    private func admit() {
        while active < limit, queue.first?.ready == true {
            active += 1
            queue.removeFirst().continuation.resume()
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let waiter = queue.remove(at: index)
        waiter.notification?.cancel()
        waiter.continuation.resume(throwing: CancellationError())
        admit()
    }

    public func run<T: Sendable>(onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                 _ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let queued = active >= limit || !queue.isEmpty
        if queued {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                    // Register FIFO position before yielding to any UI callback.
                    let notification = onQueueStateChange.map { notify in
                        Task {
                            await notify(true)
                            guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
                            queue[i].ready = true
                            admit()
                        }
                    }
                    queue.append(.init(id: id, continuation: continuation, notification: notification, ready: notification == nil))
                    admit()
                }
            } onCancel: { Task { await self.cancel(id) } }
        } else { active += 1 }
        defer { active -= 1; admit() }
        if queued { await onQueueStateChange?(false) }
        try Task.checkCancellation()
        return try await operation()
    }
}

public enum StoryImageRuntimeSettings {
    public static let autoGenerateKey = "story.image.autoGenerateEnabled"
    public static let autoPortraitKey = "story.image.autoFirstPortraitEnabled"
    public static let didChange = Notification.Name("YueJing.story.imagePreferencesChanged")
    public static let maxConcurrentKey = "story.image.maxConcurrent"
    private static let migration = NSLock()
    private static let pureTavernSessions = OSAllocatedUnfairLock(initialState: Set<UUID>())
    public static func setPureTavern(_ pure: Bool, sessionID: UUID) {
        pureTavernSessions.withLock { sessions in
            if pure { _ = sessions.insert(sessionID) }
            else { _ = sessions.remove(sessionID) }
        }
    }
    public static func autoPortraitAllowed(sessionID: UUID, defaults: UserDefaults = .standard) -> Bool {
        !pureTavernSessions.withLock { $0.contains(sessionID) } && autoPortraitEnabled(defaults: defaults)
    }

    public static func autoGenerateEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: autoGenerateKey) == nil || defaults.bool(forKey: autoGenerateKey)
    }
    public static func setAutoGenerateEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        _ = autoPortraitEnabled(defaults: defaults)
        defaults.set(enabled, forKey: autoGenerateKey)
    }
    /// Snapshot the previous shared option exactly once before either control can be changed.
    public static func autoPortraitEnabled(defaults: UserDefaults = .standard) -> Bool {
        if let value = defaults.object(forKey: autoPortraitKey) as? Bool { return value }
        return migration.withLock {
            if let value = defaults.object(forKey: autoPortraitKey) as? Bool { return value }
            let value = autoGenerateEnabled(defaults: defaults)
            defaults.set(value, forKey: autoPortraitKey)
            return value
        }
    }
    public static func setAutoPortraitEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: autoPortraitKey)
        if defaults === UserDefaults.standard { NotificationCenter.default.post(name: didChange, object: nil) }
    }
    public static func maxConcurrent(defaults: UserDefaults = .standard) -> Int {
        defaults.object(forKey: maxConcurrentKey) == nil ? 2 : min(4, max(1, defaults.integer(forKey: maxConcurrentKey)))
    }
    // Rapid consecutive writes must reach the actor in persistence order.
    private static let pendingUpdate = OSAllocatedUnfairLock(initialState: Task<Void, Never>?.none)
    public static func setMaxConcurrent(_ value: Int, defaults: UserDefaults = .standard) {
        let limit = min(4, max(1, value))
        pendingUpdate.withLockUnchecked { pending in
            defaults.set(limit, forKey: maxConcurrentKey)
            let previous = pending
            pending = Task {
                await previous?.value
                await StoryImageGenerationLimiter.shared.setLimit(limit)
            }
        }
    }
}
