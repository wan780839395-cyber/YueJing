import Foundation
import os

/// Coordinates per-turn cast indexing with downstream visual pipelines (director & main illustrations).
/// Downstream visual tasks wait for the current turn's cast indexing (if running) so they always
/// receive freshly extracted character dossiers, while never blocking on portrait image rendering
/// and never stalling when cast indexing is disabled, unconfigured, or fails.
public final class StoryCastIndexingBarrier: Sendable {
    public static let shared = StoryCastIndexingBarrier()

    private struct Key: Hashable {
        let sessionID: UUID
        let turn: Int
    }

    private struct State {
        var active: [Key: Set<UUID>] = [:]
        var waiters: [Key: [UUID: CheckedContinuation<Void, Never>]] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Synchronously register an in-flight cast indexing task for `(sessionID, turn)`.
    @discardableResult
    public func begin(sessionID: UUID, turn: Int) -> UUID {
        let token = UUID()
        let key = Key(sessionID: sessionID, turn: turn)
        state.withLock { $0.active[key, default: []].insert(token) }
        return token
    }

    /// Synchronously release a previously registered token and resume any waiters once no active tokens remain.
    public func end(sessionID: UUID, turn: Int, token: UUID) {
        let key = Key(sessionID: sessionID, turn: turn)
        let toResume: [CheckedContinuation<Void, Never>] = state.withLock { st in
            guard var tokens = st.active[key] else { return [] }
            tokens.remove(token)
            if tokens.isEmpty {
                st.active.removeValue(forKey: key)
                let pending = st.waiters.removeValue(forKey: key) ?? [:]
                return Array(pending.values)
            } else {
                st.active[key] = tokens
                return []
            }
        }
        for continuation in toResume {
            continuation.resume()
        }
    }

    public func isRunning(sessionID: UUID, turn: Int) -> Bool {
        let key = Key(sessionID: sessionID, turn: turn)
        return state.withLock { !($0.active[key]?.isEmpty ?? true) }
    }

    /// Wait until any active cast indexing for `(sessionID, turn)` completes, or until `maxWaitSeconds` elapses.
    /// Returns immediately with zero delay when no cast indexing is active.
    public func waitIfRunning(sessionID: UUID, turn: Int, maxWaitSeconds: Double = 65) async {
        let key = Key(sessionID: sessionID, turn: turn)
        guard state.withLock({ !($0.active[key]?.isEmpty ?? true) }) else { return }
        guard !Task.isCancelled else { return }

        let waiterID = UUID()
        let timeoutTask: Task<Void, Never>? = maxWaitSeconds > 0 ? Task { [weak self] in
            let nanos = UInt64(max(0.05, maxWaitSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            self?.cancelWaiter(key: key, waiterID: waiterID)
        } : nil
        defer { timeoutTask?.cancel() }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldResumeImmediately: Bool = state.withLock { st in
                    if st.active[key]?.isEmpty ?? true {
                        return true
                    }
                    st.waiters[key, default: [:]][waiterID] = continuation
                    return false
                }
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        } onCancel: {
            self.cancelWaiter(key: key, waiterID: waiterID)
        }
    }

    private func cancelWaiter(key: Key, waiterID: UUID) {
        let pending: CheckedContinuation<Void, Never>? = state.withLock { st in
            guard var bucket = st.waiters[key], let cont = bucket.removeValue(forKey: waiterID) else {
                return nil
            }
            if bucket.isEmpty {
                st.waiters.removeValue(forKey: key)
            } else {
                st.waiters[key] = bucket
            }
            return cont
        }
        pending?.resume()
    }
}
