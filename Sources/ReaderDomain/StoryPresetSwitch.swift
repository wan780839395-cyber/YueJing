import Foundation

/// A WebKit document only knows the prompt handlers, bindings and helpers of
/// its original preset. A name is a request for review, never a new binding.
public struct StoryPresetSwitchRequest: Equatable, Sendable {
    public let sessionID: UUID
    public let sessionPresetID: String?
    public let sourceID: String?
    public let target: StoryPresetSummary

    public static func resolve(_ name: String, in catalog: [StoryPresetSummary]) -> StoryPresetSummary? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let matches = catalog.filter { $0.name == key }
        guard matches.count == 1, let target = matches.first, target.canSelect else { return nil }
        return target
    }

    public init(sessionID: UUID, sessionPresetID: String?, sourceID: String?, target: StoryPresetSummary) {
        self.sessionID = sessionID
        self.sessionPresetID = sessionPresetID
        self.sourceID = sourceID
        self.target = target
    }

    public func isCurrent(defaults: UserDefaults = .standard) -> Bool {
        StoryPresetSelection.active(sessionPresetID: sessionPresetID, defaults: defaults) == sourceID
    }
}

/// The native confirmation sheet sees counts. The underlying immutable copy
/// stays in the domain and is checked again after user interaction.
public struct StoryPresetSwitchReview: Sendable {
    fileprivate let version: StoryPresetVersion
    public let automaticScripts: Int
    public let processors: Bool
    public let automaticModelTasks: Int

    fileprivate init(_ version: StoryPresetVersion) {
        self.version = version
        automaticScripts = version.scheduledTasks.filter {
            $0.autoRunsInBrowser && !$0.hasLiteralNativeHook && ($0.startsBrowserWithHost || $0.messageInterval != nil)
        }.count
        processors = version.hasBrowserProcessors
        automaticModelTasks = version.scheduledTasks.filter {
            !$0.disabled && $0.autoEnabled && !$0.buttonActivated && !$0.usesBrowserHost &&
            $0.permitsScheduledModelCall && !$0.scaffold.isEmpty && StoryPresetInterval($0) != nil
        }.count
    }
}

extension LibraryStore {
    /// Read and compare on the store actor. Global selection belongs to the UI
    /// and must also be rechecked there after returning from this call.
    public func reviewStoryPresetSwitch(
        _ request: StoryPresetSwitchRequest, confirming prior: StoryPresetSwitchReview? = nil
    ) throws -> StoryPresetSwitchReview {
        try Task.checkCancellation()
        let live = try storyCastSnapshot(request.sessionID)
        guard live.presetID == request.sessionPresetID, request.sourceID != request.target.id,
              StoryPresetSwitchRequest.resolve(request.target.name, in: try storyPresets()) == request.target
        else { throw StoryPresetStorageError.changed }
        let version = try storyPreset(id: request.target.id)
        guard version.summary == request.target, version.summary.canSelect else { throw StoryPresetStorageError.blocked }
        if let prior {
            guard prior.version == version else { throw StoryPresetStorageError.changed }
            return prior
        }
        return StoryPresetSwitchReview(version)
    }
}
