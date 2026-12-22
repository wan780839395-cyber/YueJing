import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo is an identity anchor. A plot or style edit is never permission to buy another.
public enum StoryPortraitMethod: String, Codable, Sendable {
    case redesign, retainIdentity, restyle, upload, legacy

    public var usesReference: Bool { self == .retainIdentity || self == .restyle }
    public var title: String {
        switch self {
        case .redesign: "重新定妆"
        case .retainIdentity: "保留长相重绘"
        case .restyle: "更换造型"
        case .upload: "本地选图"
        case .legacy: "原有定妆"
        }
    }
}

/// Shared immutable snapshots keep accepted/candidate photos out of the inline
/// storage of every SwiftUI card and every still-empty character record.
public final class StoryPortraitVersion: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let path: String
    public let bodyID: UUID?
    public let turn: Int
    public let method: StoryPortraitMethod
    public let prompt: String?
    public let referenceReceipt: StoryImageReferenceReceipt?
    public let fingerprint: String?
    let automatic: Bool?

    init(path: String, bodyID: UUID?, turn: Int, method: StoryPortraitMethod,
         prompt: String? = nil, referenceReceipt: StoryImageReferenceReceipt? = nil, fingerprint: String? = nil,
         automatic: Bool? = nil) {
        self.id = UUID()
        self.path = path
        self.bodyID = bodyID
        self.turn = turn
        self.method = method
        self.prompt = prompt
        self.referenceReceipt = referenceReceipt
        self.fingerprint = fingerprint
        self.automatic = automatic
    }

    public var displayPath: String { StoryPortraitFiles.currentPath(path) }

    public static func == (lhs: StoryPortraitVersion, rhs: StoryPortraitVersion) -> Bool {
        lhs === rhs || (lhs.id == rhs.id && lhs.path == rhs.path && lhs.bodyID == rhs.bodyID &&
                        lhs.turn == rhs.turn && lhs.method == rhs.method && lhs.prompt == rhs.prompt &&
                        lhs.referenceReceipt == rhs.referenceReceipt && lhs.fingerprint == rhs.fingerprint && lhs.automatic == rhs.automatic)
    }
}

public enum StoryPortraitIssue: LocalizedError, Equatable, Sendable {
    case missing, mismatchedLabels, rejected(Int), locked, differentBody, stale, invalidImage, notKnown
    case incomplete, unconfigured, referencesDisabled, alreadyDrawing
    public var errorDescription: String? {
        switch self {
        case .missing: "参考图缺失或无法读取，未发送绘图请求。可重新选图，或明确选择不带旧照的重新定妆。"
        case .mismatchedLabels: "参考图与用途数量不符，未发送绘图请求。"
        case .rejected(let code): "接口拒绝了含参考图的请求（HTTP \(code)），没有自动改用纯文字重试。"
        case .locked: "当前定妆照已锁定，请先解锁。"
        case .differentBody: "身体已经更换，需先确认另行定妆。旧照不会用作新身体的参考。"
        case .stale: "人物或定妆状态已经改变，请重新查看后再操作。"
        case .invalidImage: "无法解码照片，原有定妆照已保留。"
        case .notKnown: "当前人物暂不可用。"
        case .incomplete: "请先补齐定妆需要的人物资料。"
        case .alreadyDrawing: "这个人的上次定妆还在处理中，完成后可以再选。"
        case .unconfigured: "请先在模型设置中配置生图模型。"
        case .referencesDisabled: "已关闭参考图发送。可以重新定妆或选择本地照片，不会发送旧照。"
        }
    }
}

/// Binds a retry button to the exact failed attempt on the same person and body.
/// A restored interrupted first submission has no failure ID yet.
public struct StoryPortraitRetry: Equatable, Sendable {
    public let characterID: UUID
    let bodyID: UUID?
    let failureID: UUID?
}

public struct StoryPortraitState: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case offered, declined, approved }
    /// nil is an untouched record, including pre-upgrade saves. A failed or interrupted
    /// submission must wait for a manual retry, even across process restarts.
    public enum FirstRequest: String, Codable, Sendable { case pending, attempted, manualOnly, restored }

    public internal(set) var acceptedBodyID: UUID?
    public internal(set) var accepted: StoryPortraitVersion?
    public internal(set) var candidate: StoryPortraitVersion?
    public internal(set) var history: [StoryPortraitVersion] = []
    // String keys preserve deterministic ordering in sorted-key timeline snapshots.
    fileprivate var decisions: [String: Decision] = [:]
    // A character can return to a prior body. Keep the chosen image and the
    // lock with that body, without reactivating a deliberately detached photo.
    fileprivate var chosenByBody: [String: UUID] = [:]
    fileprivate var lockedBodies: [String: Bool] = [:]
    public internal(set) var firstRequest: FirstRequest?
    public internal(set) var pendingSessionID: UUID?
    public internal(set) var failureMessage: String?
    public internal(set) var failureBodyID: UUID?
    var failureID: UUID?
    public internal(set) var failedPrompt: String?
    public internal(set) var failedMethod: StoryPortraitMethod?
    public internal(set) var failedStyling: String?

    public init() {}
}

public enum StoryPortraitFiles {
    public static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("StoryCharacterPortraits", isDirectory: true)
    }()

    // A device restore may change the app container's prefix. Only rebase our own
    // immutable UUID filenames, never arbitrary user or plugin paths.
    static func currentPath(_ path: String) -> String {
        guard path.contains("/Library/Application Support/StoryCharacterPortraits/") else { return path }
        let file = URL(fileURLWithPath: path)
        guard file.deletingLastPathComponent().lastPathComponent == "StoryCharacterPortraits",
              UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else { return path }
        return directory.appendingPathComponent(file.lastPathComponent).path
    }

    /// Normalize orientation and discard metadata, including GPS and maker notes.
    /// The caller supplies the target's long edge. Never enlarge a smaller source.
    public static func renderPhoto(_ data: Data, requested: Int? = nil) throws -> Data {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw StoryPortraitIssue.invalidImage }
        let longSide = max(width, height)
        let dimension = requested.flatMap { $0 > 0 ? min(longSide, $0) : nil } ?? longSide
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: dimension
        ]
        let output = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw StoryPortraitIssue.invalidImage }
        try Task.checkCancellation()
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw StoryPortraitIssue.invalidImage }
        return output as Data
    }

    /// Call off the main actor. Reject a missing file, an empty file and a non-image response.
    public static func isReadable(_ path: String) -> Bool {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                     [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        return isImage(source)
    }

    static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return isImage(source)
    }

    private static func isImage(_ source: CGImageSource) -> Bool {
        CGImageSourceGetCount(source) > 0 && CGImageSourceGetStatus(source) == .statusComplete &&
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil
    }
}

extension StoryCharacterVisualSheet {
    private var portraitBodyKey: String { bodyIdentity?.uuidString ?? "original" }

    public var activePortrait: StoryPortraitVersion? {
        guard dossier.isKnown else { return nil }
        if portrait.acceptedBodyID == bodyIdentity { return portrait.accepted }
        guard let selected = portrait.chosenByBody[portraitBodyKey] else { return nil }
        return portrait.history.last { $0.id == selected && $0.bodyID == bodyIdentity }
    }

    /// Rendering never opens a file synchronously. The sender checks the file just before use.
    public var portraitDisplayPath: String? {
        guard dossier.isKnown else { return nil }
        if portrait.acceptedBodyID == bodyIdentity {
            guard let path = referenceImagePath, !path.isEmpty else { return nil }
            return StoryPortraitFiles.currentPath(path)
        }
        return activePortrait?.displayPath
    }

    public var portraitReferencePath: String? {
        guard let path = portraitDisplayPath, StoryPortraitFiles.isReadable(path) else { return nil }
        return path
    }

    public var portraitCandidate: StoryPortraitVersion? {
        guard dossier.isKnown, portrait.candidate?.bodyID == bodyIdentity else { return nil }
        return portrait.candidate
    }

    public var portraitFailure: String? {
        guard dossier.isKnown, portrait.failureBodyID == bodyIdentity else { return nil }
        return portrait.failureMessage
    }

    public var portraitRetry: StoryPortraitRetry? {
        guard dossier.isKnown, !portraitLocked, !portraitRequiresApproval, portraitCandidate == nil else { return nil }
        let interrupted = portrait.firstRequest == .attempted && bodyIdentity == nil && portraitDisplayPath == nil
        guard portraitFailure != nil || interrupted else { return nil }
        return StoryPortraitRetry(characterID: id, bodyID: bodyIdentity, failureID: portrait.failureID)
    }

    public var portraitNeedsConsent: Bool {
        guard bodyIdentity != nil, dossier.isKnown, !dossier.isArchived, dossier.life != .deceased else { return false }
        return portraitDisplayPath == nil && portraitDecision == nil
    }

    public var portraitRequiresApproval: Bool {
        guard bodyIdentity != nil, portraitDisplayPath == nil else { return false }
        return portraitDecision != .approved
    }

    public var portraitDecision: StoryPortraitState.Decision? {
        bodyIdentity.flatMap { portrait.decisions[$0.uuidString] }
    }

    public var portraitLocked: Bool {
        portrait.lockedBodies[portraitBodyKey] == true
    }

    fileprivate mutating func setPortraitLock(_ lock: Bool) {
        let key = portraitBodyKey
        portrait.lockedBodies[key] = lock ? true : nil
    }

    public var isFirstPortraitForNewBody: Bool { bodyIdentity != nil && portraitDisplayPath == nil }

    public var canStartFirstPortrait: Bool {
        guard locked, dossier.isKnown, !dossier.isArchived, ![.deceased, .rumoredDead, .missing].contains(dossier.life),
              bodyIdentity == nil, portraitDisplayPath == nil, portraitCandidate == nil, !portraitLocked,
              portraitFailure == nil, lastPortraitFingerprint == nil else { return false }
        return portrait.firstRequest == nil || portrait.firstRequest == .pending
    }

    /// Several player identities may coexist in the same branch, even under the
    /// same name. Only the selected one participates in an automatic scan.
    public func isActivePortraitOwner(profile: StoryCharacterProfile?) -> Bool {
        guard isProtagonist else { return true }
        guard let cast = profile?.cast else { return personaOwnerID == nil }
        guard let selected = cast.activePersona else { return false }
        if let personaOwnerID { return selected.id == personaOwnerID && !selected.usesCharacterProfile }
        if !selected.usesCharacterProfile { return selected.id == id }
        return !cast.personas.contains { !$0.usesCharacterProfile && $0.id == id }
    }

    /// A revised pending first portrait can replace queued work. An attempt that
    /// crossed the submission boundary, even if its response was lost, cannot.
    public func replacesQueuedPortrait(_ queued: StoryCharacterVisualSheet, sessionID: UUID,
                                       priorProfile: StoryCharacterProfile?, profile: StoryCharacterProfile?) -> Bool {
        guard id == queued.id, canStartFirstPortrait, isActivePortraitOwner(profile: profile),
              portrait.firstRequest == .pending, portrait.pendingSessionID == sessionID,
              queued.portrait.firstRequest == .pending, queued.portrait.pendingSessionID == sessionID else { return false }
        return majorPortraitFingerprint(profile: profile) != queued.majorPortraitFingerprint(profile: priorProfile)
    }

    func portraitProfile(_ profile: StoryCharacterProfile?) -> StoryCharacterProfile? {
        guard isProtagonist, bodyIdentity == nil, let profile,
              profile.cast?.activePersona?.usesCharacterProfile != false, isActivePortraitOwner(profile: profile)
        else { return nil }
        return profile
    }

    private func portraitDossier(profile: StoryCharacterProfile?) -> StoryPersonDossier {
        var details = dossier
        if let hero = portraitProfile(profile) {
            details.seed([.gender: hero.gender, .age: hero.age, .species: hero.race], source: .player)
        }
        return details
    }

    public func portraitIdentityDescription(profile: StoryCharacterProfile?) -> String {
        portraitDossier(profile: profile).identityDescription
    }

    func portraitIdentity(profile: StoryCharacterProfile?, restyling: Bool = false) -> (gender: String, age: String, species: String, appearance: String) {
        // A protagonist profile belongs to the original body. Do not inject it into a replacement.
        let hero = portraitProfile(profile)
        let details = portraitDossier(profile: profile)
        func preferred(_ text: String, _ fallback: String?) -> String {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? (fallback ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : value
        }
        let appearance = [details.appearanceDescription, preferred(appearanceTokens, hero?.appearanceNote)]
            .map { StoryAppearance.identityTraits($0, dossier: details, separateOutfit: restyling || !outfitTokens.isEmpty) }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return (details.gender, details.age, details.species, appearance)
    }

    /// Legacy profiles can have a stale physical description in free-form notes.
    /// Omit the conflicting clause instead of attributing someone else's traits to this subject.
    func portraitRoleContext(profile: StoryCharacterProfile?, restyling: Bool) -> String {
        let facts = portraitDossier(profile: profile)
        let entries: [String]
        if let hero = portraitProfile(profile) {
            entries = [hero.identity, hero.personality] + hero.traits.sorted { $0.key < $1.key }.map(\.value)
        } else {
            entries = [roleTag, notes, favorabilityImpression]
        }
        let separators = CharacterSet(charactersIn: "，,、;；。|\n")
        let identityLabels: Set<String> = ["性别","性別","年龄","外貌年龄","发色","瞳色","服装","gender","sex","age","hair color","eye color","outfit"]
        return entries.flatMap { $0.components(separatedBy: separators) }.compactMap { raw -> String? in
            let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { return nil }
            if let colon = piece.firstIndex(where: { ":：=＝".contains($0) }),
               identityLabels.contains(piece[..<colon].trimmingCharacters(in: .whitespaces).lowercased()) { return nil }
            let consistent = StoryAppearance.identityTraits(piece, dossier: facts, separateOutfit: restyling || !outfitTokens.isEmpty)
            return piece == consistent ? piece : nil
        }.joined(separator: "; ")
    }

    /// Manual studio generation only requires a known record with a valid name.
    /// Missing gender/age/appearance stays an optional suggestion instead of disabling the button.
    public func canManuallyDrawPortrait(profile: StoryCharacterProfile? = nil) -> Bool {
        guard dossier.isKnown else { return false }
        return !Self.isUnspecifiedPortraitValue(name)
    }

    private static func isUnspecifiedPortraitValue(_ value: String) -> Bool {
        StoryPersonDossier.unknownValues.contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static let genericRoleTags: Set<String> = ["主角", "配角", "角色卡", "角色", "人物", "路人", "npc"]

    /// Automatic first-portrait gate (Scheme A): requires a valid name plus either gender
    /// or at least one recognizable appearance/clothing/identity cue. Age is never a hard blocker.
    public func missingPortraitDetails(profile: StoryCharacterProfile? = nil) -> [String] {
        let identity = portraitDossier(profile: profile)
        func unspecified(_ value: String) -> Bool { Self.isUnspecifiedPortraitValue(value) }
        var missing: [String] = []
        if unspecified(name) { missing.append("姓名") }
        let hasGender = !unspecified(identity.gender)
        let physicalTraits = [dossier.face, dossier.body, dossier.skin, dossier.hairColor,
                              dossier.eyeColor, dossier.marks, dossier.hairstyle,
                              identity.species, identity.age, dossier.apparentAge]
        let hasPhysical = physicalTraits.contains { !unspecified($0) }
        let appearance = StoryAppearance.identityTraits(appearanceTokens, dossier: identity, separateOutfit: true)
        let hasAppearanceText = !unspecified(appearance) && appearance != roleTag
        let hero = portraitProfile(profile)
        let hasHeroNote = !unspecified(hero?.appearanceNote ?? "") || !unspecified(hero?.identity ?? "")
        let trimmedRole = roleTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSpecificRole = !unspecified(trimmedRole) && !Self.genericRoleTags.contains(trimmedRole.lowercased())
        let hasIdentityCue = hasSpecificRole || !unspecified(dossier.identity) || !unspecified(dossier.occupation)
            || !unspecified(dossier.faction) || !unspecified(outfitTokens) || hasHeroNote
        if !hasGender && !hasPhysical && !hasAppearanceText && !hasIdentityCue {
            missing.append("性别或外貌特征")
        }
        return missing
    }

    /// Optional suggestions displayed in the portrait studio without blocking manual generation.
    public func suggestedPortraitDetails(profile: StoryCharacterProfile? = nil) -> [String] {
        let identity = portraitDossier(profile: profile)
        func unspecified(_ value: String) -> Bool { Self.isUnspecifiedPortraitValue(value) }
        var suggestions: [String] = []
        if unspecified(identity.gender) { suggestions.append("性别") }
        if unspecified(identity.age) && unspecified(dossier.apparentAge) { suggestions.append("年龄或外貌年龄") }
        let physicalTraits = [dossier.face, dossier.body, dossier.skin, dossier.hairColor,
                              dossier.eyeColor, dossier.marks, dossier.hairstyle]
        let appearance = StoryAppearance.identityTraits(appearanceTokens, dossier: identity, separateOutfit: true)
        let heroNote = portraitProfile(profile)?.appearanceNote ?? ""
        if physicalTraits.allSatisfy(unspecified) && unspecified(appearance) && unspecified(heroNote) {
            suggestions.append("外貌描写")
        }
        return suggestions
    }

    mutating func activatePortrait(_ version: StoryPortraitVersion) {
        if let path = referenceImagePath, !path.isEmpty, path != version.path {
            let previous = portrait.accepted ?? StoryPortraitVersion(
                path: path, bodyID: portrait.acceptedBodyID, turn: effectiveTurnIndex,
                method: .legacy, fingerprint: lastPortraitFingerprint)
            portrait.chosenByBody[previous.bodyID?.uuidString ?? "original"] = previous.id
            portrait.history.removeAll { $0.path == previous.path }
            portrait.history.append(previous)
        }
        portrait.history.removeAll { $0.path == version.path }
        portrait.chosenByBody[version.bodyID?.uuidString ?? "original"] = nil
        portrait.acceptedBodyID = version.bodyID
        portrait.accepted = version
        portrait.candidate = nil
        portrait.firstRequest = .manualOnly
        portrait.pendingSessionID = nil
        referenceImagePath = version.path
        lastPortraitFingerprint = version.fingerprint
        clearPortraitFailure()
    }

    public mutating func detachPortrait() {
        guard !portraitLocked else { return }
        let key = portraitBodyKey
        portrait.chosenByBody[key] = nil
        guard portrait.acceptedBodyID == bodyIdentity else {
            clearPortraitFailure()
            return
        }
        if let path = referenceImagePath, !path.isEmpty {
            let previous = portrait.accepted ?? StoryPortraitVersion(
                path: path, bodyID: bodyIdentity, turn: effectiveTurnIndex,
                method: .legacy, fingerprint: lastPortraitFingerprint)
            portrait.history.removeAll { $0.path == path }
            portrait.history.append(previous)
        }
        portrait.accepted = nil
        portrait.firstRequest = .manualOnly
        portrait.pendingSessionID = nil
        referenceImagePath = nil
        lastPortraitFingerprint = nil
        clearPortraitFailure()
    }

    /// Saving identity corrections in the manual preview must not send an image
    /// before the user presses Generate.
    public mutating func chooseManualFirstPortrait() {
        if portrait.firstRequest == nil || portrait.firstRequest == .pending {
            portrait.firstRequest = .manualOnly
            portrait.pendingSessionID = nil
        }
    }

    mutating func clearPortraitFailure() {
        portrait.failureMessage = nil
        portrait.failureBodyID = nil
        portrait.failureID = nil
        portrait.failedMethod = nil
        portrait.failedPrompt = nil
        portrait.failedStyling = nil
    }
}

public enum StoryPortraitAction: Sendable {
    case offered, approve, decline
    case lock(Bool), discardCandidate, adoptCandidate, restore(UUID)
}

extension StoryCharacterVisualStore {
    /// Intended for a background task, since adoption checks the actual local file.
    @discardableResult
    public static func applyPortrait(_ action: StoryPortraitAction, to expected: StoryCharacterVisualSheet,
                                     sessionID: UUID, turn: Int, defaults: UserDefaults = .standard) throws -> StoryCharacterVisualSheet {
        let version: StoryPortraitVersion?
        switch action {
        case .adoptCandidate: version = expected.portraitCandidate
        case .restore(let id): version = expected.portrait.history.first { $0.id == id }
        default: version = nil
        }
        if let version {
            guard version.bodyID == expected.bodyIdentity else { throw StoryPortraitIssue.differentBody }
            guard StoryPortraitFiles.isReadable(version.displayPath) else { throw StoryPortraitIssue.missing }
        }
        return try atomicPortraitChange(sessionID: sessionID, characterID: expected.id, turn: turn, defaults: defaults) { sheet in
            guard sheet.bodyIdentity == expected.bodyIdentity, sheet.referenceImagePath == expected.referenceImagePath,
                  sheet.portrait == expected.portrait else { throw StoryPortraitIssue.stale }
            switch action {
            case .offered, .decline, .approve:
                guard let body = sheet.bodyIdentity, sheet.portraitDisplayPath == nil else { throw StoryPortraitIssue.stale }
                switch action {
                case .offered:
                    guard sheet.portraitNeedsConsent else { throw StoryPortraitIssue.stale }
                    sheet.portrait.decisions[body.uuidString] = .offered
                case .decline: sheet.portrait.decisions[body.uuidString] = .declined
                case .approve:
                    guard sheet.portraitDecision != .approved,
                          sheet.majorPortraitFingerprint() == expected.majorPortraitFingerprint() else {
                        throw StoryPortraitIssue.stale
                    }
                    sheet.portrait.decisions[body.uuidString] = .approved
                default: break
                }
            case .lock(let lock):
                guard sheet.portraitDisplayPath != nil else { throw StoryPortraitIssue.stale }
                sheet.setPortraitLock(lock)
            case .discardCandidate:
                guard sheet.portraitCandidate != nil else { throw StoryPortraitIssue.stale }
                sheet.portrait.candidate = nil
            case .adoptCandidate, .restore:
                guard let version else { throw StoryPortraitIssue.stale }
                guard !sheet.portraitLocked else { throw StoryPortraitIssue.locked }
                guard !sheet.portraitRequiresApproval else { throw StoryPortraitIssue.differentBody }
                sheet.activatePortrait(version)
            }
        }
    }
}
