import UIKit

/// A finite grace period for in-flight work, not a promise of unlimited background execution.
@MainActor final class StoryActiveRequestLifecycle {
    static let shared = StoryActiveRequestLifecycle()
    private var tokens: Set<UUID> = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var generation: UUID?
    private var previousIdleSetting = false

    @discardableResult func begin(reason: String) -> UUID {
        let token = UUID()
        let first = tokens.isEmpty
        tokens.insert(token)
        if first {
            previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            generation = token
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: reason) { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.releaseBackgroundTask()
                }
            }
        }
        return token
    }

    func end(_ token: UUID) {
        guard tokens.remove(token) != nil, tokens.isEmpty else { return }
        UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
        releaseBackgroundTask()
    }

    private func releaseBackgroundTask() {
        generation = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
