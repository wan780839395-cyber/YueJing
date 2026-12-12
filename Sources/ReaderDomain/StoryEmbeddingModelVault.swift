import Foundation

/// The form and the frozen request see metadata only. Independent keys live in a different
/// non-synchronizing Keychain item from all text and image model records.
public struct StoryEmbeddingProfile: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let revision: UUID
    public let name: String
    public let endpoint: String
    public let model: String
    public let hasKey: Bool
}

enum StoryEmbeddingConsentError: LocalizedError {
    case address, unavailable, changed, name, key, disabled
    var errorDescription: String? {
        switch self {
        case .address: return "嵌入模型需要完整的 HTTPS 地址，以 /embeddings 结尾，不能带账号、查询参数或片段。"
        case .unavailable: return "同源嵌入需要 HTTPS 聊天补全或文字补全地址。也可以选择独立的 HTTPS 嵌入档案。"
        case .changed: return "检索档案、对话模型或授权已改变，请重新确认检索模型，或切回本机检索。"
        case .name: return "请填写嵌入档案名称。"
        case .key: return "更换嵌入地址后不能沿用密钥，请重新输入或明确选择无需密钥。"
        case .disabled: return "远程检索需要先启用向量记忆，并为已保存的对话主模型开启直接发送。"
        }
    }
}

/// An approval pins the full chat and embedding paths, not just a host or a friendly profile name.
public struct StoryEmbeddingApproval: Identifiable, Equatable, Sendable, Codable {
    public private(set) var id: UUID
    fileprivate mutating func renew() { id = UUID() }
    public let chatEndpoint: String
    public let chatModel: String
    public let endpoint: String
    public let model: String
    public let profile: StoryEmbeddingProfile?
    private let chatProtocol: StoryModelProtocol
    private let binding: UUID?

    public init(chat: StoryModelConfiguration, model: String, profile: StoryEmbeddingProfile? = nil) throws {
        id = UUID()
        chatEndpoint = chat.endpoint.absoluteString
        chatModel = chat.model
        chatProtocol = chat.runtime.protocolSettings.kind
        binding = chat.embeddingBindingID
        self.profile = profile
        self.model = profile?.model ?? model
        if let profile { endpoint = profile.endpoint }
        else if let sibling = try? Self.sibling(of: chat) { endpoint = sibling }
        else { throw StoryEmbeddingConsentError.unavailable }
        _ = try validatedTarget(for: chat)
    }

    static func sibling(of chat: StoryModelConfiguration) throws -> String {
        var path = chat.endpoint.absoluteString
        if path.hasSuffix("/") { path.removeLast() }
        let suffix: String
        switch chat.runtime.protocolSettings.kind {
        case .chat: suffix = "/chat/completions"
        case .text:
            guard !path.hasSuffix("/chat/completions") else { throw StoryModelVaultError.invalidEndpoint }
            suffix = "/completions"
        case .gemini: throw StoryModelVaultError.invalidEndpoint
        }
        guard chat.endpoint.baseURL == nil, chat.endpoint.scheme?.lowercased() == "https", path.hasSuffix(suffix)
        else { throw StoryModelVaultError.invalidEndpoint }
        return String(path.dropLast(suffix.count)) + "/embeddings"
    }

    public static func supportsSameService(_ chat: StoryModelConfiguration) -> Bool {
        (try? sibling(of: chat)) != nil
    }

    static func checkedTarget(_ endpoint: String, model: String) throws -> URL {
        guard endpoint.lowercased().hasPrefix("https://"), endpoint.hasSuffix("/embeddings")
        else { throw StoryEmbeddingConsentError.address }
        let config: StoryModelConfiguration
        do { config = try StoryModelVault.configuration(endpoint: endpoint, model: model) }
        catch StoryModelVaultError.invalidEndpoint { throw StoryEmbeddingConsentError.address }
        guard config.endpoint.absoluteString.utf8.elementsEqual(endpoint.utf8),
              config.endpoint.path.hasSuffix("/embeddings") else { throw StoryEmbeddingConsentError.address }
        return config.endpoint
    }

    func validatedTarget(for chat: StoryModelConfiguration) throws -> URL {
        guard chat.directStorySend else { throw StoryEmbeddingConsentError.disabled }
        guard chat.credentialScope == .chat, chat.assignedProfileID == nil, chat.featureBinding == nil,
              chat.endpoint.baseURL == nil, chat.endpoint.absoluteString.utf8.elementsEqual(chatEndpoint.utf8),
              chat.model.utf8.elementsEqual(chatModel.utf8), chat.runtime.protocolSettings.kind == chatProtocol,
              binding == chat.embeddingBindingID else { throw StoryEmbeddingConsentError.changed }
        if let profile {
            guard profile.endpoint == endpoint, profile.model.utf8.elementsEqual(model.utf8)
            else { throw StoryEmbeddingConsentError.changed }
        } else {
            guard (try? Self.sibling(of: chat)) == endpoint else { throw StoryEmbeddingConsentError.unavailable }
        }
        return try Self.checkedTarget(endpoint, model: model)
    }
}

public enum StoryEmbeddingModelVault {
    public static let enabledKey = "story.tavern.vectorMemory.enabled"
    // This is only an opaque, revocable reference. Restoring defaults cannot grant access to a
    // different Keychain item, and switching back to local still works if the device is locked.
    public static let selectionKey = "story.tavern.vectorMemory.authorizationID"
    private static let lock = NSLock()

    static func hasSelection(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey) && UUID(uuidString: defaults.string(forKey: selectionKey) ?? "") != nil
    }

    public struct Snapshot: Sendable {
        public let profiles: [StoryEmbeddingProfile]
        public let chat: StoryModelConfiguration?
        public let active: StoryEmbeddingApproval?
        public let needsReview: Bool
    }

    private struct Saved: Codable {
        let metadata: StoryEmbeddingProfile
        let key: String
    }

    private struct Book: Codable {
        var profiles: [Saved] = []
        var approval: StoryEmbeddingApproval?
    }

    /// Synchronous, serialized Keychain operations. The store is created and consumed within one
    /// executor turn. Tests supply isolated preferences and an in-memory record instead.
    struct Store {
        let storage: StoryModelVault.ProfileStorage
        let defaults: UserDefaults
        let readChat: () throws -> StoryModelVault.Record?

        static var live: Self {
            Self(storage: StoryModelVault.embeddingStorage, defaults: .standard, readChat: StoryModelVault.read)
        }

        private func read() throws -> Book {
            guard let data = try storage.read() else { return Book() }
            guard let book = try? JSONDecoder().decode(Book.self, from: data)
            else { throw StoryModelVaultError.unavailable }
            return book
        }

        private func write(_ book: Book) throws {
            try storage.write(JSONEncoder().encode(book))
            if book.approval == nil { defaults.removeObject(forKey: selectionKey) }
        }

        func snapshot() throws -> Snapshot {
            try lock.withLock {
                let book = try read()
                let chat = try readChat()?.validated()
                let selected = hasSelection(defaults)
                let active = chat.flatMap { resolve(in: book, for: $0) }
                return Snapshot(profiles: book.profiles.map(\.metadata), chat: chat,
                                active: active, needsReview: selected && active == nil)
            }
        }

        // nil means keep this exact record's old key. Empty explicitly means no Authorization.
        @discardableResult
        func save(replacing previous: StoryEmbeddingProfile?, name: String, endpoint: String,
                  model: String, apiKey: String?) throws -> StoryEmbeddingProfile {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw StoryEmbeddingConsentError.name }
            _ = try StoryEmbeddingApproval.checkedTarget(endpoint, model: model)
            return try lock.withLock {
                var book = try read()
                let index = previous.flatMap { old in book.profiles.firstIndex { $0.metadata == old } }
                if previous != nil && index == nil { throw StoryEmbeddingConsentError.changed }
                let key: String
                if let apiKey { key = apiKey }
                else {
                    guard let index, book.profiles[index].metadata.endpoint == endpoint
                    else { throw StoryEmbeddingConsentError.key }
                    key = book.profiles[index].key
                }
                if !key.isEmpty { try StoryModelVault.validateKey(key) }
                let profile = StoryEmbeddingProfile(id: previous?.id ?? UUID(), revision: UUID(), name: name,
                    endpoint: endpoint, model: model, hasKey: !key.isEmpty)
                let saved = Saved(metadata: profile, key: key)
                if let index { book.profiles[index] = saved }
                else { book.profiles.append(saved) }
                if book.approval?.profile?.id == profile.id { book.approval = nil }
                try write(book)
                return profile
            }
        }

        func delete(_ profile: StoryEmbeddingProfile) throws {
            try lock.withLock {
                var book = try read()
                guard let index = book.profiles.firstIndex(where: { $0.metadata == profile })
                else { throw StoryEmbeddingConsentError.changed }
                book.profiles.remove(at: index)
                if book.approval?.profile?.id == profile.id { book.approval = nil }
                try write(book)
            }
        }

        func approve(_ choice: StoryEmbeddingApproval) throws {
            try lock.withLock {
                guard defaults.bool(forKey: enabledKey), let chat = try readChat()?.validated()
                else { throw StoryEmbeddingConsentError.disabled }
                var book = try read()
                _ = try choice.validatedTarget(for: chat)
                if let profile = choice.profile, !book.profiles.contains(where: { $0.metadata == profile }) {
                    throw StoryEmbeddingConsentError.changed
                }
                var approved = choice
                approved.renew()
                book.approval = approved
                try write(book)
                defaults.set(approved.id.uuidString, forKey: selectionKey)
            }
        }

        private func resolve(in book: Book, for chat: StoryModelConfiguration) -> StoryEmbeddingApproval? {
            guard defaults.bool(forKey: enabledKey), let token = defaults.string(forKey: selectionKey),
                  let active = book.approval, token == active.id.uuidString,
                  (try? active.validatedTarget(for: chat)) != nil else { return nil }
            if let profile = active.profile, !book.profiles.contains(where: { $0.metadata == profile }) { return nil }
            return active
        }

        func active(for chat: StoryModelConfiguration) throws -> StoryEmbeddingApproval? {
            try lock.withLock {
                guard chat.directStorySend, hasSelection(defaults) else { return nil }
                let book = try read()
                guard let active = resolve(in: book, for: chat), let live = try readChat()?.validated(),
                      (try? active.validatedTarget(for: live)) != nil else { return nil }
                return active
            }
        }

        func credential(for frozen: StoryEmbeddingApproval, chat: StoryModelConfiguration) throws -> String {
            try lock.withLock {
                let book = try read()
                guard let current = resolve(in: book, for: chat), current == frozen,
                      current.model.utf8.elementsEqual(frozen.model.utf8), let record = try readChat()
                else { throw StoryEmbeddingConsentError.changed }
                let live = try record.validated()
                _ = try current.validatedTarget(for: live)
                let chatKey = try StoryModelVault.credential(for: chat, record: record, requireDirectApproval: true)
                guard let profile = current.profile else { return chatKey }
                guard let saved = book.profiles.first(where: { $0.metadata == profile }),
                      saved.metadata.model.utf8.elementsEqual(current.model.utf8),
                      saved.metadata.hasKey == !saved.key.isEmpty else { throw StoryEmbeddingConsentError.changed }
                if !saved.key.isEmpty { try StoryModelVault.validateKey(saved.key) }
                return saved.key
            }
        }
    }

    public static func snapshot() async throws -> Snapshot {
        try Task.checkCancellation()
        return try Store.live.snapshot()
    }

    public static func save(replacing profile: StoryEmbeddingProfile?, name: String,
                            endpoint: String, model: String, apiKey: String?) async throws {
        try Task.checkCancellation()
        try Store.live.save(replacing: profile, name: name, endpoint: endpoint, model: model, apiKey: apiKey)
    }

    public static func delete(_ profile: StoryEmbeddingProfile) async throws {
        try Task.checkCancellation()
        try Store.live.delete(profile)
    }

    public static func approve(_ choice: StoryEmbeddingApproval) async throws {
        try Task.checkCancellation()
        try Store.live.approve(choice)
    }

    public static func useLocal(defaults: UserDefaults = .standard) {
        lock.withLock { defaults.removeObject(forKey: selectionKey) }
    }

    public static func active(for chat: StoryModelConfiguration) async throws -> StoryEmbeddingApproval? {
        try Task.checkCancellation()
        let result = try Store.live.active(for: chat)
        try Task.checkCancellation()
        return result
    }
}
