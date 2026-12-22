import Foundation

public extension Notification.Name {
    static let storyModelFallbackDidSwitch = Notification.Name("YueJing.StoryModelFallbackDidSwitch")
}

/// Ordered, extensible fallback route preferences per model role (`chat`, `summary`, `image`).
/// Stores an ordered `[UUID]` list referencing saved `StoryModelProfile` records so users can
/// start with a single clean backup slot and add Backup 2 / Backup 3 on demand without
/// re-entering endpoints or API keys.
public enum StoryModelFallbackRouting {
    private final class RouteCooldownStore: @unchecked Sendable {
        private let lock = NSLock()
        private var expiries: [String: Date] = [:]

        func record(key: String, until expiry: Date) {
            lock.withLock { expiries[key] = expiry }
        }

        func clear(key: String) {
            lock.withLock { expiries.removeValue(forKey: key) }
        }

        func isCoolingDown(key: String, now: Date) -> Bool {
            lock.withLock {
                guard let expiry = expiries[key] else { return false }
                if expiry > now { return true }
                expiries.removeValue(forKey: key)
                return false
            }
        }

        func resetAll() {
            lock.withLock { expiries.removeAll() }
        }
    }

    private static let lock = NSLock()
    private static let cooldownStore = RouteCooldownStore()
    public static let defaultCooldownSeconds: TimeInterval = 180

    private static func routeKey(role: StoryModelProfileRole, endpoint: URL, model: String) -> String {
        "\(role.rawValue)|\(endpoint.absoluteString.lowercased())|\(model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    /// True for upstream outage / throttling / timeout errors where temporarily cooling down a failing
    /// route avoids repeatedly stalling for 30–60s before failing over. Never triggers on HTTP 400/422.
    public static func isCooldownTrigger(_ error: Error) -> Bool {
        if error is CancellationError || error is StoryModelVaultError { return false }
        if let transport = error as? StoryModelTransportError {
            switch transport {
            case .http(let status):
                return status == 408 || status == 429 || (500...599).contains(status)
            default:
                return false
            }
        }
        if let conn = error as? StoryModelConnectionError {
            switch conn {
            case .timeout, .connectionLost, .unreachable, .tlsHandshake, .dns:
                return true
            case .ats, .tlsCertificate:
                return false
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: ns.code) {
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                 .dnsLookupFailed, .notConnectedToInternet, .badServerResponse, .zeroByteResource:
                return true
            default:
                return false
            }
        }
        return false
    }

    public static func recordRouteFailure(
        role: StoryModelProfileRole,
        endpoint: URL,
        model: String,
        duration: TimeInterval = defaultCooldownSeconds,
        now: Date = Date()
    ) {
        guard duration > 0 else { return }
        cooldownStore.record(key: routeKey(role: role, endpoint: endpoint, model: model), until: now.addingTimeInterval(duration))
    }

    public static func clearRouteCooldown(role: StoryModelProfileRole, endpoint: URL, model: String) {
        cooldownStore.clear(key: routeKey(role: role, endpoint: endpoint, model: model))
    }

    public static func isRouteCoolingDown(
        role: StoryModelProfileRole,
        endpoint: URL,
        model: String,
        now: Date = Date()
    ) -> Bool {
        cooldownStore.isCoolingDown(key: routeKey(role: role, endpoint: endpoint, model: model), now: now)
    }

    public static func resetAllCooldowns() {
        cooldownStore.resetAll()
    }

    public static func storageKey(for role: StoryModelProfileRole) -> String {
        "story.modelFallback.profileIDs.\(role.rawValue).v1"
    }

    public static let imageFallbackOn400Key = "story.modelFallback.image.on400.v1"
    public static let imageArtisticRetryOn400Key = "story.modelFallback.image.artisticRetryOn400.v1"

    public static func profileIDs(for role: StoryModelProfileRole, defaults: UserDefaults = .standard) -> [UUID] {
        lock.withLock {
            let raw = defaults.stringArray(forKey: storageKey(for: role)) ?? []
            var seen = Set<UUID>()
            var result: [UUID] = []
            for token in raw {
                if let id = UUID(uuidString: token), seen.insert(id).inserted {
                    result.append(id)
                }
            }
            return result
        }
    }

    public static func setProfileIDs(_ ids: [UUID], for role: StoryModelProfileRole, defaults: UserDefaults = .standard) {
        lock.withLock {
            var seen = Set<UUID>()
            let unique = ids.filter { seen.insert($0).inserted }
            if unique.isEmpty {
                defaults.removeObject(forKey: storageKey(for: role))
            } else {
                defaults.set(unique.map(\.uuidString), forKey: storageKey(for: role))
            }
        }
        resetAllCooldowns()
        NotificationCenter.default.post(name: .storyModelConfigurationDidChange, object: nil)
    }

    public static func removeProfileID(_ id: UUID, defaults: UserDefaults = .standard) {
        for role in StoryModelProfileRole.allCases {
            let existing = profileIDs(for: role, defaults: defaults)
            if existing.contains(id) {
                setProfileIDs(existing.filter { $0 != id }, for: role, defaults: defaults)
            }
        }
    }

    public static func imageFallbackOn400(defaults: UserDefaults = .standard) -> Bool {
        lock.withLock {
            defaults.object(forKey: imageFallbackOn400Key) as? Bool ?? true
        }
    }

    public static func setImageFallbackOn400(_ value: Bool, defaults: UserDefaults = .standard) {
        lock.withLock { defaults.set(value, forKey: imageFallbackOn400Key) }
    }

    public static func imageArtisticRetryOn400(defaults: UserDefaults = .standard) -> Bool {
        lock.withLock {
            defaults.object(forKey: imageArtisticRetryOn400Key) as? Bool ?? true
        }
    }

    public static func setImageArtisticRetryOn400(_ value: Bool, defaults: UserDefaults = .standard) {
        lock.withLock { defaults.set(value, forKey: imageArtisticRetryOn400Key) }
    }

    /// Classifies transient / quota / upstream failures where switching to a backup text route
    /// is safe and helpful (never on user cancellation or local vault validation errors).
    public static func shouldFallbackText(_ error: Error) -> Bool {
        if error is CancellationError || error is StoryModelVaultError { return false }
        if let transport = error as? StoryModelTransportError {
            switch transport {
            case .http(let status):
                return status == 402 || status == 408 || status == 429 || (500...599).contains(status)
            case .malformed:
                return true
            default:
                return false
            }
        }
        if let conn = error as? StoryModelConnectionError {
            switch conn {
            case .timeout, .connectionLost, .unreachable, .tlsHandshake, .dns:
                return true
            case .ats, .tlsCertificate:
                return false
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: ns.code) {
            case .cancelled:
                return false
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                 .dnsLookupFailed, .notConnectedToInternet, .badServerResponse, .zeroByteResource:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// Classifies image failures eligible for automatic backup image route failover.
    public static func shouldFallbackImage(_ error: Error, allow400: Bool) -> Bool {
        if error is CancellationError || error is StoryModelVaultError { return false }
        if let issue = error as? StoryPortraitIssue {
            switch issue {
            case .rejected(let status):
                return allow400 && (status == 400 || status == 422)
            default:
                return false
            }
        }
        if let transport = error as? StoryModelTransportError {
            switch transport {
            case .http(let status):
                if allow400 && (status == 400 || status == 422) { return true }
                return status == 402 || status == 408 || status == 429 || (500...599).contains(status)
            case .malformed:
                return true
            default:
                return false
            }
        }
        if let conn = error as? StoryModelConnectionError {
            switch conn {
            case .timeout, .connectionLost, .unreachable, .tlsHandshake, .dns:
                return true
            case .ats, .tlsCertificate:
                return false
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: ns.code) {
            case .cancelled:
                return false
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                 .dnsLookupFailed, .notConnectedToInternet, .badServerResponse, .zeroByteResource:
                return true
            default:
                return false
            }
        }
        return false
    }

    private static let zhArtisticWrapper = "【虚构文学概念美术分镜 · 中全景电影剧照构图 · 戏剧明暗对照与柔和侧逆轮廓光 · 动作以从容对峙与舞台编排呈现 · 严格忠实人物原定外貌与服化剪裁】"
    private static let enArtisticWrapper = "[Fictional literary concept art still · medium-wide theatrical framing · chiaroscuro rim lighting · poised artistic choreography · faithful canonical character design and tailoring]"

    /// Wraps an image prompt in universal, genre-agnostic fine-art/theatrical framing without
    /// altering or covering up any canonical character design, outfit, or worldview.
    public static func artisticReframedPrompt(_ prompt: String, language: StoryIllustrationPromptLanguage) -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.contains(zhArtisticWrapper) || trimmed.contains(enArtisticWrapper) {
            return trimmed
        }
        let prefix = language == .chinese ? zhArtisticWrapper : enArtisticWrapper
        return "\(prefix)\n\(trimmed)"
    }

    public static func isArtisticallyReframed(_ prompt: String) -> Bool {
        prompt.contains(zhArtisticWrapper) || prompt.contains(enArtisticWrapper)
    }

    public static func notifySwitch(role: StoryModelProfileRole, profileName: String, model: String) {
        NotificationCenter.default.post(
            name: .storyModelFallbackDidSwitch,
            object: nil,
            userInfo: [
                "role": role.rawValue,
                "profileName": profileName,
                "model": model
            ]
        )
    }
}
