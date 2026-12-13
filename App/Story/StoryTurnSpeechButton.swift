import AVFAudio
import ReaderDomain
import SwiftUI

/// A line belongs to a specific cell. A late disappearance or delegate callback from the
/// previous cell must never stop its replacement, even after replaying the same line.
@MainActor
protocol StorySpeechOutput: AnyObject {
    func play(_ text: String, voiceID: String?, cancelled: @escaping @MainActor @Sendable () -> Void,
              finished: @escaping @MainActor @Sendable () -> Void)
    func pause() -> Bool
    func resume() -> Bool
    func stop()
}

@MainActor
final class StorySpeechPlayback: ObservableObject {
    static let shared = StorySpeechPlayback(audio: StorySystemSpeech())
    @Published private(set) var owner: UUID?
    @Published private(set) var position: Int?
    @Published private(set) var paused = false
    private(set) var sessionID: UUID?
    private let audio: any StorySpeechOutput
    private var playbackID: UUID?
    private var lines: [StorySpeechLine] = []

    init(audio: any StorySpeechOutput) { self.audio = audio }

    func toggle(owner next: UUID, text: String, voiceID: String?, readerMounted: Bool, active: Bool, sessionID: UUID? = nil) {
        guard !readerMounted, active else { stop(owner: next); return }
        if owner == next { stop(owner: next); return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let line = StorySpeechLine(source: next, sequence: 0, role: .character, speaker: "", text: text, voiceID: voiceID)
        start(owner: next, sessionID: sessionID, lines: [line], from: 0, readerMounted: readerMounted, active: active)
    }

    func start(owner next: UUID, sessionID: UUID?, lines: [StorySpeechLine], from index: Int,
               readerMounted: Bool, active: Bool) {
        guard !readerMounted, active, lines.indices.contains(index) else { stop(owner: next); return }
        if let owner { stop(owner: owner) }
        self.sessionID = sessionID
        self.lines = lines
        owner = next
        position = index
        playCurrent()
    }

    private func playCurrent() {
        guard let owner, let position, lines.indices.contains(position), !paused else { return }
        let request = UUID()
        let line = lines[position]
        playbackID = request
        audio.play(line.text, voiceID: line.voiceID, cancelled: { [weak self] in
            guard let self, self.playbackID == request else { return }
            self.stop(owner: owner)
        }) { [weak self] in
            guard let self, self.playbackID == request else { return }
            self.advance(owner: owner, finished: true)
        }
    }

    func pause(owner id: UUID) {
        guard owner == id, !paused else { return }
        paused = true
        if !audio.pause() {
            // Some voices cannot pause during startup. Keep the line and replay it on resume.
            playbackID = nil
            audio.stop()
        }
    }

    func resume(owner id: UUID, readerMounted: Bool, active: Bool) {
        guard owner == id, paused else { return }
        guard !readerMounted, active else { stop(owner: id); return }
        paused = false
        if playbackID != nil, audio.resume() { return }
        playCurrent()
    }

    func skip(owner id: UUID) { advance(owner: id, finished: false) }

    private func advance(owner id: UUID, finished: Bool) {
        guard owner == id, let index = position else { return }
        guard lines.indices.contains(index + 1) else { stop(owner: id); return }
        playbackID = nil
        if !finished { audio.stop() }
        position = index + 1
        if !paused { playCurrent() }
    }

    func stop(sessionID id: UUID) {
        guard sessionID == id, let owner else { return }
        stop(owner: owner)
    }

    func stop(owner id: UUID) {
        guard owner == id else { return }
        playbackID = nil
        owner = nil
        sessionID = nil
        position = nil
        lines = []
        paused = false
        audio.stop()
    }

    nonisolated static func prose(_ raw: String) -> String {
        StoryFrontendBlockParser.narrativeProse(in: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum StorySpeechVoice {
    /// Only installed mainland Mandarin voices compete. Keep the system choice on quality ties.
    static func mandarinVoiceID(_ voices: [(id: String, language: String, quality: Int)],
                                 systemID: String?) -> String? {
        voices.filter {
            ["zh-cn", "zh-hans-cn", "cmn-cn", "cmn-hans-cn"].contains($0.language.lowercased().replacingOccurrences(of: "_", with: "-"))
        }.sorted {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            if ($0.id == systemID) != ($1.id == systemID) { return $0.id == systemID }
            return $0.id < $1.id
        }.first?.id ?? systemID
    }
}

@MainActor
private final class StorySystemSpeech: StorySpeechOutput {
    private var synthesizer: AVSpeechSynthesizer?
    private var delegate: StorySpeechCompletion?

    func play(_ text: String, voiceID: String?, cancelled: @escaping @MainActor @Sendable () -> Void,
              finished: @escaping @MainActor @Sendable () -> Void) {
        stop()
        let speech = AVSpeechSynthesizer()
        // Let the system manage audio for foreground theater speech.
        speech.usesApplicationAudioSession = false
        let callback = StorySpeechCompletion(finished, cancelled: cancelled)
        speech.delegate = callback
        delegate = callback
        synthesizer = speech
        let line = AVSpeechUtterance(string: text)
        let voices = AVSpeechSynthesisVoice.speechVoices()
        if let voiceID, let selected = voices.first(where: { $0.identifier == voiceID }) {
            line.voice = selected
        } else {
            let fallback = AVSpeechSynthesisVoice(language: "zh-CN")
            let best = StorySpeechVoice.mandarinVoiceID(
                voices.map { ($0.identifier, $0.language, Int($0.quality.rawValue)) }, systemID: fallback?.identifier
            )
            line.voice = voices.first { $0.identifier == best } ?? fallback
        }
        speech.speak(line)
    }

    func pause() -> Bool { synthesizer?.pauseSpeaking(at: .immediate) == true }
    func resume() -> Bool { synthesizer?.continueSpeaking() == true }

    func stop() {
        synthesizer?.delegate = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        delegate = nil
    }
}

/// Each synth speaks one message. Only the immutable callback crosses to the main actor.
private final class StorySpeechCompletion: NSObject, AVSpeechSynthesizerDelegate {
    private let complete: @MainActor @Sendable () -> Void
    private let cancelled: @MainActor @Sendable () -> Void

    init(_ complete: @escaping @MainActor @Sendable () -> Void, cancelled: @escaping @MainActor @Sendable () -> Void) {
        self.complete = complete
        self.cancelled = cancelled
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [complete] in complete() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [cancelled] in cancelled() }
    }
}

@MainActor
struct StoryTurnSpeechButton: View {
    let turn: StoryTurn
    let session: StorySession
    let text: String
    @AppStorage(StorySpeechOptions.narratorKey) private var narratorVoice = ""

    init(turn: StoryTurn, session: StorySession, text: String? = nil) {
        self.turn = turn
        self.session = session
        self.text = text ?? turn.narration
    }

    var body: some View {
        if !turn.isSystem, turn.assistantText != nil, !text.isEmpty {
            StoryVoiceButton(text: text,
                             voiceID: turn.messageKind == .narrator ? (narratorVoice.isEmpty ? nil : narratorVoice) : session.speechVoiceID(for: turn),
                             preview: false, sessionID: session.id)
                .id(Identity(session: session.id, turn: turn.id))
                .accessibilityIdentifier("story.turn.speech.\(turn.sequence)")
        }
    }

    private struct Identity: Hashable {
        let session: UUID
        let turn: UUID
    }
}

@MainActor
private struct StoryVoiceButton: View {
    let text: String
    let voiceID: String?
    let preview: Bool
    var sessionID: UUID? = nil
    @ObservedObject private var playback = StorySpeechPlayback.shared
    @Environment(\.isReaderMounted) private var readerMounted
    @Environment(\.scenePhase) private var phase
    @State private var owner = UUID()
    @State private var empty = false
    private var playing: Bool { playback.owner == owner }

    var body: some View {
        Button {
            let spoken = playing || preview ? text : StorySpeechPlayback.prose(text)
            if !playing, spoken.isEmpty { empty = true; return }
            playback.toggle(owner: owner, text: spoken, voiceID: voiceID,
                            readerMounted: readerMounted, active: phase == .active, sessionID: sessionID)
        } label: {
            Label(playing ? "停止朗读" : preview ? "试听" : "朗读本条",
                  systemImage: playing ? "stop.circle.fill" : "speaker.wave.2")
                .labelStyle(.iconOnly)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(readerMounted || phase != .active)
        .onChange(of: readerMounted) { if $0 { playback.stop(owner: owner) } }
        .onChange(of: phase) { if $0 != .active { playback.stop(owner: owner) } }
        .onChange(of: text) { _ in playback.stop(owner: owner) }
        .onChange(of: voiceID) { _ in playback.stop(owner: owner) }
        .onDisappear { playback.stop(owner: owner) }
        .alert("这条消息没有可朗读的正文", isPresented: $empty) {
            Button("知道了", role: .cancel) {}
        } message: { Text("朗读会跳过思考、折叠内容和网页卡片。") }
    }
}

@MainActor
struct StorySpeakerVoicePicker: View {
    @Binding var selection: String?
    var title: String = "朗读声音"
    var savesImmediately = false

    var body: some View {
        NavigationLink {
            StoryVoiceList(selection: $selection, title: title, savesImmediately: savesImmediately)
        } label: {
            LabeledContent(title, value: label)
        }
        .accessibilityIdentifier("story.cast.speechVoice")
    }

    private var label: String {
        guard let selection else { return "自动选择普通话" }
        return AVSpeechSynthesisVoice(identifier: selection)?.name ?? "原声音不可用"
    }
}

@MainActor
private struct StoryVoiceList: View {
    @Binding var selection: String?
    let title: String
    let savesImmediately: Bool
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var search = ""

    private var matches: [AVSpeechSynthesisVoice] {
        voices.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.language.localizedCaseInsensitiveContains(search)
                || language($0).localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        List {
            Section {
                row("自动选择普通话", subtitle: "优先本机高质量普通话", id: nil)
                if let selection, !voices.contains(where: { $0.identifier == selection }) {
                    Text("原声音在本机不可用。朗读时暂用普通话，原选择会保留。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text(savesImmediately ? "点击喇叭试听，点击名字选择。所选系统声音将在本机的故事中使用。"
                                      : "仅使用系统提供的声音。点击喇叭试听，点击名字选择。返回人物表单保存后生效。")
            }
            Section("本机声音") {
                ForEach(matches, id: \.identifier) { voice in
                    row(voice.name, subtitle: language(voice) + " · " + voice.language, id: voice.identifier)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "按名称或语言查找")
        .onAppear {
            voices = AVSpeechSynthesisVoice.speechVoices().sorted {
                if $0.language.hasPrefix("zh") != $1.language.hasPrefix("zh") { return $0.language.hasPrefix("zh") }
                return ($0.language, $0.name, $0.identifier) < ($1.language, $1.name, $1.identifier)
            }
        }
    }

    private func language(_ voice: AVSpeechSynthesisVoice) -> String {
        Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
    }

    private func row(_ title: String, subtitle: String, id: String?) -> some View {
        HStack {
            Button {
                selection = id
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(title).foregroundStyle(.primary)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selection == id { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityAddTraits(selection == id ? .isSelected : [])
            StoryVoiceButton(text: "你好，我们在渡口见。Hello, see you there.", voiceID: id, preview: true)
        }
    }
}
