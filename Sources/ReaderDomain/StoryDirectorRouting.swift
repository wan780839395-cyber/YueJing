import Foundation

/// Shared by the model badge, the prologue and the actual director transport.
/// An empty selection may follow the user's rule. A broken selection never does.
public enum StoryDirectorRouting {
    public enum Role: Sendable, Equatable { case director, summary, chat, image }

    public enum Issue: LocalizedError, Equatable, Sendable {
        case missingDirector, missingImage, unavailable(Role), needsConsent(Role)

        public var destination: Role {
            switch self {
            case .missingDirector: .summary
            case .missingImage: .image
            case .unavailable(let role), .needsConsent(let role): role
            }
        }

        public var message: String {
            switch self {
            case .missingDirector: "未配置导演模型。请选择专用文字档案或配置摘要模型。"
            case .missingImage: "未配置生图模型。定妆和场景插图需要可用的绘图配置。"
            case .unavailable(.director): "指定的导演档案已失效或暂时无法读取。请重新选择，未改用其他模型。"
            case .unavailable(.summary): "摘要模型档案无法读取。请检查原配置，未改用主对话。"
            case .unavailable(.chat): "导演跟随的主对话模型不可用。请检查主对话配置。"
            case .unavailable(.image): "生图模型档案无法读取。请检查生图配置。"
            case .needsConsent: "导演模型未获自动直发许可。可手动补画一次，也可以调整授权。"
            }
        }

        public var errorDescription: String? { message }
    }

    public static var dedicated: Bool {
        UserDefaults.standard.object(forKey: "story.feature.model." + StoryFeatureModelSlot.illustrationDirector.rawValue) != nil
    }

    public static func choose<Value>(dedicated: Bool, followChat: Bool,
                                     read: (Role) throws -> Value?) throws -> (role: Role, value: Value) {
        func checked(_ role: Role) throws -> Value? {
            do { return try read(role) } catch { throw Issue.unavailable(role) }
        }
        if dedicated {
            guard let value = try checked(.director) else { throw Issue.unavailable(.director) }
            return (.director, value)
        }
        if let value = try checked(.summary) { return (.summary, value) }
        guard followChat else { throw Issue.missingDirector }
        guard let value = try checked(.chat) else { throw Issue.unavailable(.chat) }
        return (.chat, value)
    }

    public static func textModel(_ role: Role) throws -> StoryModelConfiguration? {
        switch role {
        case .director:
            guard let id = StoryFeatureModelRouting.profileID(for: .illustrationDirector),
                  var model = try StoryModelVault.loadConfiguration(forProfileID: id) else { return nil }
            model.featureBinding = (.illustrationDirector, id)
            return model
        case .summary: return try StoryModelVault.loadSummaryConfiguration()
        case .chat: return try StoryModelVault.load()
        case .image: return nil
        }
    }

    static func resolve() throws -> (role: Role, value: StoryModelConfiguration) {
        let follow = UserDefaults.standard.bool(forKey: StoryInlineImageGuidance.directorFollowChatKey)
        let route = try choose(dedicated: dedicated, followChat: follow, read: textModel)
        if route.role == .director { return route }
        let scoped = try StoryIllustrationDirector.selectedModel(summary: route.role == .summary ? route.value : nil,
                                                                chat: route.role == .chat ? route.value : nil, follow: follow)
        return (route.role, scoped)
    }
}

public enum StoryOpeningIllustration: Equatable, Sendable {
    case skip
    case attention(StoryDirectorRouting.Issue)
    case ready

    /// This is a local check, including when returning from configuration.
    /// No model selection, scheduler slot or automatic permission is changed.
    public static func inspect(_ text: String, mode: StoryInlineImageGuidance.Mode, automatic: Bool) async -> Self {
        guard mode == StoryInlineImageGuidance.mode() else { return .skip }
        return decide(text, mode: mode, automatic: automatic,
                      selectAutomatically: StoryInlineImageGuidance.autoIllustrate(),
                      drawAutomatically: StoryImageRuntimeSettings.autoGenerateEnabled(),
                      resolve: StoryDirectorRouting.resolve, hasImage: { try StoryImageModelVault.load() != nil })
    }

    static func decide(_ text: String, mode: StoryInlineImageGuidance.Mode, automatic: Bool,
                       selectAutomatically: Bool, drawAutomatically: Bool,
                       resolve: () throws -> (role: StoryDirectorRouting.Role, value: StoryModelConfiguration),
                       hasImage: () throws -> Bool) -> Self {
        guard mode.usesPostProcessing, !automatic || (selectAutomatically && drawAutomatically),
              StoryIllustrationDirector.canIllustrateProse(text) else { return .skip }
        var consent: StoryDirectorRouting.Role?
        if mode == .directorAPI {
            do {
                let choice = try resolve()
                if automatic && !choice.value.directStorySend { consent = choice.role }
            } catch let issue as StoryDirectorRouting.Issue { return .attention(issue) }
            catch { return .attention(.unavailable(.director)) }
        }
        do { guard try hasImage() else { return .attention(.missingImage) } }
        catch { return .attention(.unavailable(.image)) }
        if let consent { return .attention(.needsConsent(consent)) }
        return .ready
    }
}
