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

    public static func split(_ text: String) -> [StoryImageSegment] {
        var segments: [StoryImageSegment] = []
        var prose = text.startIndex
        var cursor = prose
        while let open = text.range(of: "[img:", options: .caseInsensitive, range: cursor..<text.endIndex) {
            cursor = open.upperBound
            var depth = 1
            var prompt = ""
            while cursor < text.endIndex {
                let ch = text[cursor]
                text.formIndex(after: &cursor)
                if ch == "\\", cursor < text.endIndex, "\\[]".contains(text[cursor]) {
                    prompt.append(text[cursor]); text.formIndex(after: &cursor); continue
                }
                if ch == "[" { depth += 1 }
                if ch == "]" { depth -= 1; if depth == 0 { break } }
                prompt.append(ch)
            }
            prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard depth == 0, !prompt.isEmpty else { continue }
            if prose < open.lowerBound { segments.append(.text(String(text[prose..<open.lowerBound]))) }
            segments.append(.imagePrompt(prompt))
            prose = cursor
        }
        if prose < text.endIndex { segments.append(.text(String(text[prose...]))) }
        return segments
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

public enum StoryImageGenerator {
    /// Injected transports receive credential-free requests. Only the built-in transport reads the image key for the POST.
    public typealias Fetch = @Sendable (URLRequest) async throws -> Data

    // Keep the original function type (including trailing-closure and function-reference clients).
    public static func generate(prompt: String, configuration: StoryImageModelConfiguration, fetch: Fetch?) async throws -> Data {
        try await generate(prompt: prompt, configuration: configuration, onQueueStateChange: nil, fetch: fetch)
    }

    public static func generate(prompt: String, configuration: StoryImageModelConfiguration,
                                onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                                fetch: Fetch? = nil) async throws -> Data {
        if let fetch {
            return try await perform(prompt: prompt, configuration: configuration, fetch: fetch)
        }
        return try await StoryImageGenerationLimiter.shared.run(onQueueStateChange: onQueueStateChange) {
            try await perform(prompt: prompt, configuration: configuration, fetch: nil)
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
        let operation: @Sendable () async throws -> Data = {
            var seen = Set<Data>()
            let images = (referenceImageData + loadReferenceImageData(from: Array(referenceImagePaths.prefix(2)))).filter { !$0.isEmpty && seen.insert($0).inserted }
            return try await perform(prompt: prompt, configuration: configuration, fetch: fetch, references: images)
        }
        if fetch != nil { return try await operation() }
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

    public static func characterPortraitPrompt(for sheet: StoryCharacterVisualSheet, stylePrompt: String, profile: StoryCharacterProfile? = nil, stylePreset: StoryImageStylePreset? = nil) -> String {
        var parts = ["85mm eye-level waist-up portrait of \(sheet.name), torso turned three quarters, face in the clear, relaxed hands with naturally separated fingers.",
                     "Vertical 3:4 portrait card framing (aspect ratio 3:4).",
                     "One broad key shapes the face, with a narrow rim light on the shoulder; continuous cloth folds and quiet highlights keep the silhouette legible."]
        func add(_ label: String, _ value: String) {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(label + ": " + text) }
        }
        add("Face and hair", sheet.appearanceTokens); add("Clothing", sheet.outfitTokens)
        add("Visible prop", sheet.weaponAndPropsTokens); add("Setting", stylePrompt)
        if let stylePreset { add("Rendering", stylePreset.promptTokens) }
        if sheet.isProtagonist, let profile {
            add("Secondary visual context", String((profile.polishedDossier ?? "").prefix(300)))
            add("Subject", [profile.gender, profile.age].filter { !$0.isEmpty }.joined(separator: ", "))
            add("Profile role context", ([profile.identity, profile.personality] + profile.traits.sorted { $0.key < $1.key }.map(\.value)).filter { !$0.isEmpty }.joined(separator: "; "))
        } else { add("Profile role context", [sheet.roleTag, sheet.notes, sheet.favorabilityImpression].filter { !$0.isEmpty }.joined(separator: "; ")) }
        return parts.joined(separator: " ")
    }

    public static func generateCharacterPortrait(for sheet: StoryCharacterVisualSheet, stylePrompt: String, configuration: StoryImageModelConfiguration,
                                                sessionID: UUID, effectiveTurnIndex: Int, directory: URL, defaults: UserDefaults = .standard,
                                                profile: StoryCharacterProfile? = nil, stylePreset: StoryImageStylePreset? = nil, automatic: Bool = false,
                                                fetch: Fetch? = nil) async throws -> (imageData: Data, savedPath: String, updatedSheet: StoryCharacterVisualSheet) {
        try Task.checkCancellation()
        if automatic, !StoryImageRuntimeSettings.autoGenerateEnabled(defaults: defaults) { throw CancellationError() }
        let wasStored = try StoryCharacterVisualStore.beginPortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset, automatic: automatic, defaults: defaults)
        defer { StoryCharacterVisualStore.endPortrait(sheet, sessionID: sessionID) }
        let prompt = characterPortraitPrompt(for: sheet, stylePrompt: stylePrompt, profile: profile, stylePreset: stylePreset)
        let portrait = portraitConfiguration(for: configuration)
        let paths = sheet.referenceImagePath.flatMap { $0.isEmpty ? nil : [$0] } ?? []
        let operation: @Sendable () async throws -> Data = {
            let refs = loadReferenceImageData(from: paths)
            return try await perform(prompt: prompt, configuration: portrait, fetch: fetch, references: refs,
                                     fallbackSize: paths.isEmpty && portrait.size != configuration.size ? configuration.size : nil)
        }
        let data = try await (fetch != nil ? operation() : StoryImageGenerationLimiter.shared.run(operation))
        try Task.checkCancellation()
        if automatic, !StoryImageRuntimeSettings.autoGenerateEnabled(defaults: defaults) { throw CancellationError() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Immutable filenames: a new portrait must never overwrite an earlier fork's image.
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(imageFormat(data))
        try data.write(to: url, options: .atomic)
        do {
            let updated = try StoryCharacterVisualStore.finishPortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset, wasStored: wasStored, path: url.path, turn: effectiveTurnIndex, defaults: defaults)
            return (data, url.path, updated)
        } catch {
            try FileManager.default.removeItem(at: url) // Only our unpublished UUID-named file.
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
                                  fetch: nil, probeKey: key)
        }
    }

    private static func perform(prompt: String, configuration: StoryImageModelConfiguration,
                                fetch: Fetch?, probeKey: String? = nil, references: [Data] = [], fallbackSize: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        let endpoint = configuration.endpoint
        guard endpoint.baseURL == nil, StoryImageModelVault.normalizedEndpoint(endpoint.absoluteString, preserveStoredPath: true) == endpoint.absoluteString
        else { throw StoryModelVaultError.invalidEndpoint }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelTransportError.malformed }
        let needsApproval = endpoint.scheme?.lowercased() == "http"
        let key = try probeKey ?? (fetch == nil || needsApproval ? StoryImageModelVault.credential(for: configuration) : "")
        let send: Fetch = fetch ?? { request in
            try await networkFetch(request, classifyMismatch: probeKey != nil && request.httpMethod == "POST")
        }
        var request = StoryModelSessionPolicy.request(to: endpoint, key: fetch == nil ? key : "")
        request.timeoutInterval = 120
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let chat = endpoint.path.hasSuffix("/chat/completions")
        func body(including images: [Data], size: String) throws -> Data {
            let urls = images.prefix(2).map { "data:image/\(imageFormat($0));base64,\($0.base64EncodedString())" }
            var json: [String: Any] = ["model": configuration.model]
            if chat {
                var content: Any = prompt
                if !urls.isEmpty {
                    var parts: [[String: Any]] = [["type": "text", "text": prompt]]
                    for (index, url) in urls.enumerated() {
                        parts.append(["type": "text", "text": "Reference #\(index + 1) belongs to subject \(index + 1) in the scene description. Use its facial proportions, hair and garment colors for this subject only. Stage the pose, camera and setting from the written scene."])
                        parts.append(["type": "image_url", "image_url": ["url": url]])
                    }
                    content = parts
                }
                json["messages"] = [["role": "user", "content": content]]
                json["stream"] = false
            } else {
                json["prompt"] = prompt
                json["size"] = size
                json["quality"] = configuration.quality
                json["style"] = configuration.style
                if !urls.isEmpty { json["reference_images"] = urls }
            }
            return try JSONSerialization.data(withJSONObject: json)
        }
        request.httpBody = try body(including: references, size: configuration.size)
        let response: Data
        do { response = try await send(request) }
        catch StoryModelTransportError.http(let status) where !references.isEmpty && [400, 413, 415, 422].contains(status) {
            // Only replay a rejected POST, never an ambiguous network failure or failed CDN download.
            try Task.checkCancellation()
            request.httpBody = try body(including: [], size: configuration.size)
            response = try await send(request)
        } catch StoryModelTransportError.http(let status) where !chat && references.isEmpty && fallbackSize != nil && [400, 422].contains(status) {
            try Task.checkCancellation()
            request.httpBody = try body(including: [], size: fallbackSize ?? configuration.size)
            response = try await send(request)
        }
        try Task.checkCancellation()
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
            if let image = Data(base64Encoded: compact, options: .ignoreUnknownCharacters), !image.isEmpty { return image }
        }
        guard let url = item.url, !(url.host ?? "").isEmpty, url.user == nil, url.password == nil,
              url.scheme?.lowercased() == "https" || (!chat && needsApproval && url.absoluteString == endpoint.absoluteString)
        else { throw StoryModelTransportError.malformed }
        // A URL response is a separate GET (often a signed CDN URL), never a replay of the authorized POST.
        var download = StoryModelSessionPolicy.request(to: url, key: "")
        download.timeoutInterval = 120
        let image: Data
        do { image = try await send(download) }
        catch StoryModelTransportError.http(404) where probeKey != nil {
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

    private static func networkFetch(_ request: URLRequest, classifyMismatch: Bool) async throws -> Data {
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
    public static let maxConcurrentKey = "story.image.maxConcurrent"

    public static func autoGenerateEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: autoGenerateKey) == nil || defaults.bool(forKey: autoGenerateKey)
    }
    public static func setAutoGenerateEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: autoGenerateKey)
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
