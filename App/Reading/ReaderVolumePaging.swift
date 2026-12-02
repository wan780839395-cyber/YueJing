import AVFAudio
import Combine
import SwiftUI
import UIKit

/// Public iOS 16 API reports output-volume changes, not the physical origin of a press.
/// Never plays silent audio, drives an MPVolumeView slider, or forces the volume off a limit.
@MainActor
final class ReaderVolumePaging: ObservableObject {
    static let preferenceKey = "dev.yuejing.reader.volumePaging.v1"
    enum Direction: Equatable, Sendable { case previous, next }

    nonisolated static func direction(from old: Float, to new: Float) -> Direction? {
        guard (0...1).contains(old), (0...1).contains(new), old != new else { return nil }
        return new > old ? .previous : .next
    }

    private var observation: NSKeyValueObservation?
    private var lease = UUID()
    private var ownsAmbientSession = false
    private var observedOutputs: [String] = []
    var outputChanged: Bool {
        observation != nil && observedOutputs != AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
    }

    func stop() {
        lease = UUID()
        observation?.invalidate()
        observation = nil
        guard ownsAmbientSession else { return }
        ownsAmbientSession = false
        let session = AVAudioSession.sharedInstance()
        // Speech claims .playback itself. Never deactivate a session it has already taken over.
        if session.category == .ambient { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    }

    func start(turn: @escaping @MainActor (Direction) -> Void) {
        guard observation == nil, UIApplication.shared.applicationState == .active else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default)
            try session.setActive(true)
        } catch { return }
        ownsAmbientSession = true
        let ticket = UUID()
        lease = ticket
        let outputs = session.currentRoute.outputs.map(\.uid)
        observedOutputs = outputs
        observation = session.observe(\.outputVolume, options: [.old, .new]) { @Sendable [weak self] _, change in
            guard let old = change.oldValue, let new = change.newValue,
                  let direction = Self.direction(from: old, to: new) else { return }
            Task { @MainActor [weak self] in
                guard self?.lease == ticket, UIApplication.shared.applicationState == .active,
                      AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid) == outputs else { return }
                turn(direction)
            }
        }
    }
}

/// Nonvisual, route-scoped binding. Nested playback state is observed independently of reader VM redraws.
@MainActor
struct ReaderVolumePagingInput: ViewModifier {
    let owner: UUID
    let readable: Bool
    @ObservedObject var speech: ReaderSpeechSession
    @ObservedObject var automatic: AutoReadSession
    let turn: @MainActor (ReaderVolumePaging.Direction) -> Void
    @AppStorage(ReaderVolumePaging.preferenceKey) private var enabled = false
    @StateObject private var input = ReaderVolumePaging()
    @Environment(\.scenePhase) private var scene
    @State private var mounted = false
    @State private var interrupted = false

    init(owner: UUID, readable: Bool, speech: ReaderSpeechSession, automatic: AutoReadSession,
         turn: @escaping @MainActor (ReaderVolumePaging.Direction) -> Void) {
        self.owner = owner; self.readable = readable
        self.speech = speech; self.automatic = automatic; self.turn = turn
    }

    private var eligible: Bool { mounted && enabled && readable && scene == .active && !speech.isActive && !automatic.isRunning && !interrupted }
    private func synchronize() {
        guard eligible else { input.stop(); return }
        input.start { direction in
            guard eligible else { return }
            turn(direction)
        }
    }

    func body(content: Content) -> some View {
        content.onAppear { mounted = true; synchronize() }
            .onDisappear { mounted = false; input.stop() }
            .onChange(of: eligible) { _ in synchronize() }
            .onChange(of: owner) { _ in input.stop(); synchronize() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { _ in
                guard eligible, input.outputChanged else { return }
                input.stop(); synchronize()
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { notice in
                guard let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
                interrupted = type == AVAudioSession.InterruptionType.began.rawValue
                synchronize()
            }
    }
}
