import Foundation
import ReaderDomain
import SwiftUI

struct StorySpeechLine: Identifiable, Equatable, Sendable {
    enum Role: Hashable, Sendable { case player, character, narrator }
    struct ID: Hashable, Sendable { let source: UUID; let role: Role }
    let source: UUID
    let sequence: Int
    let role: Role
    let speaker: String
    let text: String
    let voiceID: String?
    var id: ID { ID(source: source, role: role) }
}

struct StorySpeechOptions: Equatable, Sendable {
    static let playerKey = "story.speech.playerVoice"
    static let narratorKey = "story.speech.narratorVoice"
    var opening = true
    var player = true
    var character = true
    var narrator = true
    var playerVoice: String?
    var narratorVoice: String?
}

enum StorySpeechQueue {
    /// Prepare presentation text away from the main actor. The original book excerpt,
    /// hidden messages and historical system notes never enter the queue.
    static func build(session: StorySession, turns: [StoryTurn], pipeline: StoryRegexPipeline,
                      options: StorySpeechOptions) async throws -> [StorySpeechLine] {
        let text = try await transcript(session: session, turns: turns, pipeline: pipeline,
                                        options: options, includeSummaries: false)
        return text.lines
    }

    struct Transcript: Sendable {
        let lines: [StorySpeechLine]
        let summaries: [UUID: String]
    }

    /// Recap and speech must see the same cast, regex depth and message visibility.
    static func transcript(session: StorySession, turns: [StoryTurn], pipeline: StoryRegexPipeline,
                           options: StorySpeechOptions, includeSummaries: Bool) async throws -> Transcript {
        var summaries: [UUID: String] = [:]
        try Task.checkCancellation()
        let depths = pipeline.hasDisplayDepthFilter ? StoryRegexPipeline.visibleMessageDepths(in: turns) : nil
        let latest = turns.last?.sequence ?? 0
        var result: [StorySpeechLine] = []

        func reply(_ raw: String, pipeline: StoryRegexPipeline, depth: Int, messageDepth: Int?, source: UUID? = nil) -> String {
            let split = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true)
            let displayed = pipeline.displayText(split.prose, depth: depth, visibleMessageDepth: messageDepth)
            if includeSummaries, let source {
                summaries[source] = StoryTurnSummaryRecap.summary(in: displayed)
            }
            return StorySpeechPlayback.prose(displayed)
        }

        if options.opening, let opening = session.displayOpening {
            let isCharacter = session.profile?.cast?.openingSpeakerID != nil || session.openingSpeakerName != "执笔者"
            if (isCharacter ? options.character : options.narrator) {
                let text = reply(opening, pipeline: pipeline.forOpening, depth: turns.count, messageDepth: depths?.opening)
                if !text.isEmpty {
                    result.append(.init(source: session.id, sequence: 0, role: isCharacter ? .character : .narrator,
                                        speaker: isCharacter ? session.openingSpeakerName : "旁白", text: text,
                                        voiceID: isCharacter ? session.openingSpeechVoiceID : options.narratorVoice))
                }
            }
        }
        for turn in turns {
            try Task.checkCancellation()
            guard !turn.isSystem, turn.messageKind != .ooc else { continue }
            let author = pipeline.forHistory(turn)
            let depth = max(0, latest - turn.sequence)
            if options.player, let action = turn.userText {
                let displayed = author.displayAction(action, depth: depth, visibleMessageDepth: depths?[turn.sequence].action)
                let text = StorySpeechPlayback.prose(displayed)
                if !text.isEmpty {
                    result.append(.init(source: turn.id, sequence: turn.sequence, role: .player,
                                        speaker: turn.playerName ?? session.playerName, text: text, voiceID: options.playerVoice))
                }
            }
            guard let narration = turn.assistantText else { continue }
            let narrator = turn.messageKind == .narrator
            guard (narrator ? options.narrator : options.character) else { continue }
            let text = reply(narration, pipeline: author, depth: depth, messageDepth: depths?[turn.sequence].narration, source: turn.id)
            guard !text.isEmpty else { continue }
            result.append(.init(source: turn.id, sequence: turn.sequence, role: narrator ? .narrator : .character,
                                speaker: narrator ? "旁白" : (turn.speakerName ?? session.characterName), text: text,
                                voiceID: narrator ? options.narratorVoice : session.speechVoiceID(for: turn)))
        }
        try Task.checkCancellation()
        return Transcript(lines: result, summaries: summaries)
    }
}

@MainActor
struct StorySpeechQueueSheet: View {
    let session: StorySession
    let turns: [StoryTurn]
    let pipeline: StoryRegexPipeline
    let routeActive: Bool
    private let fingerprint: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isReaderMounted) private var readerMounted
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var playback = StorySpeechPlayback.shared
    @State private var owner = UUID()
    @State private var lines: [StorySpeechLine] = []
    @State private var preparing = true
    @State private var buildID: UUID?
    @AppStorage("story.speech.readOpening") private var readOpening = true
    @AppStorage("story.speech.readPlayer") private var readPlayer = true
    @AppStorage("story.speech.readCharacter") private var readCharacter = true
    @AppStorage("story.speech.readNarrator") private var readNarrator = true
    @AppStorage(StorySpeechOptions.playerKey) private var playerVoice = ""
    @AppStorage(StorySpeechOptions.narratorKey) private var narratorVoice = ""

    init(session: StorySession, turns: [StoryTurn], pipeline: StoryRegexPipeline, routeActive: Bool) {
        self.session = session
        self.turns = turns
        self.pipeline = pipeline
        self.routeActive = routeActive
        fingerprint = pipeline.cacheFingerprint
    }

    private struct Input: Equatable {
        let session: StorySession
        let turns: [StoryTurn]
        let fingerprint: String
        let options: StorySpeechOptions
    }

    private var options: StorySpeechOptions {
        .init(opening: readOpening, player: readPlayer, character: readCharacter, narrator: readNarrator,
              playerVoice: playerVoice.isEmpty ? nil : playerVoice, narratorVoice: narratorVoice.isEmpty ? nil : narratorVoice)
    }

    private var active: Bool { phase == .active && routeActive && !readerMounted }
    private var current: Int? {
        guard playback.owner == owner, playback.sessionID == session.id,
              let index = playback.position, lines.indices.contains(index) else { return nil }
        return index
    }

    var body: some View {
        let input = Input(session: session, turns: turns, fingerprint: fingerprint, options: options)
        NavigationStack {
            List {
                preferences
                playlist
            }
            .storyAutoToolSurface()
            .navigationTitle("剧情串读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { stop(); dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { controls }
        }
        .storyAutoSheetChrome()
        .task(id: input) {
            let token = UUID()
            buildID = token
            stop()
            lines = []
            preparing = true
            do {
                let next = try await StorySpeechQueue.build(session: input.session, turns: input.turns,
                                                            pipeline: pipeline, options: input.options)
                guard !Task.isCancelled, buildID == token else { return }
                lines = next
                preparing = false
            } catch {
                if !Task.isCancelled, buildID == token { preparing = false }
            }
        }
        .onAppear {
            if playback.owner != owner { playback.stop(sessionID: session.id) }
        }
        .onChange(of: active) { if !$0 { stop() } }
        .onChange(of: session.id) { _ in stop() }
        .onDisappear { buildID = nil; stop() }
        .accessibilityIdentifier("story.speech.queue")
    }

    private var preferences: some View {
        Section {
            Toggle("序幕", isOn: $readOpening)
            Toggle("玩家发言", isOn: $readPlayer)
            if readPlayer {
                StorySpeakerVoicePicker(selection: optional($playerVoice), title: "玩家声音", savesImmediately: true)
            }
            Toggle("角色回复", isOn: $readCharacter)
            Toggle("旁白", isOn: $readNarrator)
            if readNarrator {
                StorySpeakerVoicePicker(selection: optional($narratorVoice), title: "旁白声音", savesImmediately: true)
            }
        } header: {
            Text("朗读内容")
        } footer: {
            Text("角色按原讲者使用人物表单里的声音。玩家、旁白声音和以上开关保存在本机。跳过思考、按钮、网页、场外与隐藏消息。关闭本页、切换故事或离开应用会停止串读。")
        }
    }

    private func optional(_ value: Binding<String>) -> Binding<String?> {
        Binding(get: { value.wrappedValue.isEmpty ? nil : value.wrappedValue }, set: { value.wrappedValue = $0 ?? "" })
    }

    @ViewBuilder private var playlist: some View {
        let snapshot = lines
        Section("朗读顺序 · \(snapshot.count) 条") {
            if preparing {
                ProgressView("正在整理正文")
            } else if snapshot.isEmpty {
                Text("当前没有可朗读的正文。可调整上方开关。").foregroundStyle(.secondary)
            }
            ForEach(snapshot.indices, id: \.self) { index in
                let line = snapshot[index]
                Button {
                    start(at: index)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: current == index ? "speaker.wave.2.fill" : "play.circle")
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(byline(line)).font(.caption.bold()).foregroundStyle(.secondary)
                            Text(line.text).lineLimit(2).foregroundStyle(.primary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .disabled(!active)
                .accessibilityHint("从这里开始朗读")
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if readerMounted {
                Text("请先退出书籍阅读，再开始串读。").font(.footnote)
            } else if let current {
                Text("\(current + 1) / \(lines.count) · \(byline(lines[current]))")
                    .font(.caption.monospacedDigit())
            }
            Group {
                if let current {
                    ViewThatFits(in: .horizontal) {
                        HStack { playbackControls(at: current) }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                            playbackControls(at: current)
                        }
                    }
                } else {
                    Button { start(at: 0) } label: {
                        Label("从头朗读", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .disabled(preparing || lines.isEmpty)
                    .accessibilityIdentifier("story.speech.play")
                }
            }
            .buttonStyle(.bordered)
            .disabled(!active)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    @ViewBuilder private func playbackControls(at index: Int) -> some View {
        Button {
            if playback.paused {
                playback.resume(owner: owner, readerMounted: readerMounted, active: active)
            } else {
                playback.pause(owner: owner)
            }
        } label: {
            Label(playback.paused ? "继续" : "暂停", systemImage: playback.paused ? "play.fill" : "pause.fill")
        }
        .accessibilityIdentifier("story.speech.pause")
        Button("跳过") { playback.skip(owner: owner) }
            .disabled(index + 1 >= lines.count)
            .accessibilityIdentifier("story.speech.skip")
        Button("重播") { start(at: 0) }.accessibilityHint("从第一条开始")
        Button("停止", role: .destructive) { stop() }
    }

    private func byline(_ line: StorySpeechLine) -> String {
        (line.sequence == 0 ? "序幕" : "第 \(line.sequence) 幕") + " · " + line.speaker
    }

    private func start(at index: Int) {
        guard !preparing, active else { return }
        playback.start(owner: owner, sessionID: session.id, lines: lines, from: index, readerMounted: readerMounted, active: active)
    }

    private func stop() { playback.stop(owner: owner) }
}
