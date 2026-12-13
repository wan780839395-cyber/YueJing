import Foundation
import Testing
@testable import ReaderDomain
@testable import YueJing

@MainActor
struct StoryTurnSpeechTests {
    @Test func installedMandarinVoicePrefersQualityWithoutSwitchingDialect() {
        let voices = [(id: "standard", language: "zh-CN", quality: 1),
                      (id: "better", language: "zh_Hans_CN", quality: 2),
                      (id: "hk", language: "zh-HK", quality: 3)]
        #expect(StorySpeechVoice.mandarinVoiceID(voices, systemID: "standard") == "better")
        #expect(StorySpeechVoice.mandarinVoiceID(voices + [("another", "zh-CN", 2)], systemID: "better") == "better")
        #expect(StorySpeechVoice.mandarinVoiceID([], systemID: "standard") == "standard")
        #expect(StorySpeechVoice.mandarinVoiceID([], systemID: nil) == nil)
    }

    @MainActor
    private final class Audio: StorySpeechOutput {
        var spoken: [String] = []
        var voices: [String?] = []
        var finish: (@MainActor @Sendable () -> Void)?
        var cancel: (@MainActor @Sendable () -> Void)?
        var pauseSupported = true
        var resumeSupported = true
        var stops = 0

        func play(_ text: String, voiceID: String?, cancelled: @escaping @MainActor @Sendable () -> Void,
                  finished: @escaping @MainActor @Sendable () -> Void) {
            spoken.append(text)
            voices.append(voiceID)
            cancel = cancelled
            finish = finished
        }

        func pause() -> Bool { pauseSupported }
        func resume() -> Bool { resumeSupported }

        func stop() {
            stops += 1
            cancel = nil
            finish = nil
        }
    }

    @Test func speechUsesOriginalSpeakerAndOnlyNarratesVisibleProse() throws {
        var cast = StoryCast(playerName: "访客", characterName: "船夫")
        cast.members[0].speechVoiceID = "first"
        var actor = StoryCastMember(name: "灯匠")
        actor.card.nickname = "青灯"
        actor.speechVoiceID = "second"
        actor.isPresent = false
        cast.add(actor)
        let data = try JSONEncoder().encode(cast)
        let saved = try JSONDecoder().decode(StoryCast.self, from: data)
        var session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "渡口", roleKind: .original,
                                   roleName: "访客", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                   profile: saved.applying(to: .init()))
        let raw = "<think>草稿</think>来坐。<small>1️⃣ 坐下</small><details>暗记</details><html>面板</html>"
        func line(_ speaker: String, _ id: UUID?) -> StoryTurn {
            .init(id: UUID(), sequence: 1, action: "打招呼", narration: raw,
                  envelope: .init(kind: .pair, speaker: speaker, speakerID: id))
        }
        let turn = line("旧名", actor.id)
        #expect(session.characterName == "船夫")
        #expect(session.speechVoiceID(for: turn) == "second")
        #expect(session.speechVoiceID(for: line("青灯", nil)) == "second")
        #expect(session.speechVoiceID(for: line("青灯", UUID())) == nil)
        session.profile?.cast?.members[0].card.nickname = "青灯"
        #expect(session.speechVoiceID(for: line("青灯", nil)) == nil)
        #expect(StorySpeechPlayback.prose(turn.narration) == "来坐。")
        #expect(StorySpeechPlayback.prose("好。<thinking>未完成") == "好。")
        #expect(StorySpeechPlayback.prose("<html>按钮</html>") == "")
    }

    @Test func readerAndInactiveSceneBlockAdmissionAndOldCompletionsCannotStopReplays() throws {
        let audio = Audio(), playback = StorySpeechPlayback(audio: audio)
        let first = UUID(), second = UUID()
        func tap(_ owner: UUID, reader: Bool = false, active: Bool = true) {
            playback.toggle(owner: owner, text: "说话", voiceID: owner == first ? "a" : "b",
                            readerMounted: reader, active: active)
        }
        tap(first, reader: true)
        tap(first, active: false)
        #expect(audio.spoken.isEmpty && playback.owner == nil && audio.stops == 0)
        tap(first)
        let old = try #require(audio.finish)
        tap(second)
        let next = try #require(audio.finish)
        playback.stop(owner: first)
        old()
        #expect(playback.owner == second && audio.stops == 1)
        tap(second)
        #expect(playback.owner == nil && audio.stops == 2)
        tap(second)
        next()
        #expect(playback.owner == second && audio.stops == 2)
        audio.finish?()
        #expect(playback.owner == nil && audio.stops == 3)
        #expect(audio.voices == ["a", "b", "b"])
        tap(first)
        tap(first, reader: true)
        #expect(playback.owner == nil && audio.stops == 4)
    }

    private func story() throws -> StorySession {
        var cast = StoryCast(playerName: "旅人", characterName: "甲")
        cast.members[0].speechVoiceID = "A"
        var other = StoryCastMember(name: "乙")
        other.speechVoiceID = "B"
        cast.add(other)
        cast.rememberOpeningIdentities()
        cast.speakerID = other.id
        cast.members[0].card.name = "改名后"
        let saved = try JSONDecoder().decode(StoryCast.self, from: JSONEncoder().encode(cast))
        return StorySession(id: UUID(), bookID: "book", versionID: "version", bookTitle: "渡口", roleKind: .original,
                            roleName: "旅人", premise: "", opening: "原书摘录", presetID: nil, createdAt: Date(),
                            profile: saved.applying(to: .init()), customOpening: "{{char}}问好")
    }

    @Test func queueHonorsHistoricalSpeakersAndNarratorAndExcludesHiddenMessages() async throws {
        var session = try story()
        let cast = try #require(session.profile?.cast)
        let turns = [
            StoryTurn(id: UUID(), sequence: 1, action: "起身", narration: "出发",
                      envelope: .init(kind: .pair, player: "旧玩家", speaker: "乙", speakerID: cast.members[1].id)),
            StoryTurn(id: UUID(), sequence: 2, action: "秘密", narration: "不读", envelope: .init(kind: .pair, hidden: true)),
            StoryTurn(id: UUID(), sequence: 3, action: "", narration: "禁读", envelope: .init(kind: .system)),
            StoryTurn(id: UUID(), sequence: 4, action: "场外", narration: "", envelope: .init(kind: .ooc)),
            StoryTurn(id: UUID(), sequence: 5, action: "", narration: "日落", envelope: .init(kind: .narrator)),
            StoryTurn(id: UUID(), sequence: 6, action: "", narration: "等等",
                      envelope: .init(kind: .assistant, speaker: "甲", speakerID: cast.members[0].id)),
            StoryTurn(id: UUID(), sequence: 7, action: "坐下", narration: "", envelope: .init(kind: .user))
        ]
        let pipeline = StoryRegexPipeline([try .init(.display, pattern: "出发", replacement: "启程")])
        let lines = try await StorySpeechQueue.build(session: session, turns: turns, pipeline: pipeline,
                                                      options: .init(playerVoice: "P", narratorVoice: "N"))
        #expect(lines.map(\.speaker) == ["甲", "旧玩家", "乙", "旁白", "甲", "旅人"])
        #expect(lines.map(\.voiceID) == ["A", "P", "B", "N", "A", "P"])
        #expect(lines.map(\.text) == ["甲问好", "起身", "启程", "日落", "等等", "坐下"])
        #expect(Set(lines.map(\.id)).count == lines.count)
        let onlyNarrator = try await StorySpeechQueue.build(session: session, turns: turns, pipeline: pipeline,
                                                             options: .init(player: false, character: false))
        #expect(onlyNarrator.map(\.text) == ["日落"])
        session.customOpening = nil
        let noExcerpt = try await StorySpeechQueue.build(session: session, turns: [], pipeline: pipeline, options: .init())
        #expect(noExcerpt.isEmpty)
    }

    @Test func queueAndSingleLineFilterChoicesMarkupAndPrivateThinkingIdentically() async throws {
        let session = try story()
        let raw = "<think>暗一</think>渡口。<button>暗二</button><script>暗三</script><details>暗四</details>"
            + "<html>暗五</html><options><div>暗六</div>暗七</options><small>1️⃣ 暗八</small>[img:暗九]"
        let turns = [
            StoryTurn(id: UUID(), sequence: 1, action: "", narration: raw, envelope: .init(kind: .assistant)),
            StoryTurn(id: UUID(), sequence: 2, action: "", narration: "<button>空</button>", envelope: .init(kind: .assistant))
        ]
        let lines = try await StorySpeechQueue.build(session: session, turns: turns, pipeline: .init(),
                                                      options: .init(opening: false))
        #expect(lines.map(\.text) == [StorySpeechPlayback.prose(raw)])
        #expect(lines.map(\.text) == ["渡口。"])
        #expect(StorySpeechPlayback.prose("留。<style>未闭合") == "留。")
        for control in [
            "<div>未闭合的面板",
            "<UpdateVariable><Analyze>暗记</Analyze><JSONPatch>[]</JSONPatch></UpdateVariable>",
            "<JSONPatch>不朗读补丁</JSONPatch>",
            "<json_patch>未闭合的指令",
            "\n<YJ_MEMORY_V1>\n[{\"value\":\"不朗读记忆\"}]",
            "\n<YJ_RECALL_V1>\n[{\"value\":\"不朗读回忆\"}]",
            "\n```json\n{\"private\":true}\n```"
        ] {
            let text = "<em>灯亮</em>。" + control
            #expect(StorySpeechPlayback.prose(text) == "灯亮。")
            let turn = StoryTurn(id: UUID(), sequence: 1, action: "", narration: text, envelope: .init(kind: .assistant))
            let queue = try await StorySpeechQueue.build(session: session, turns: [turn], pipeline: .init(),
                                                        options: .init(opening: false))
            #expect(queue.map(\.text) == ["灯亮。"])
        }
    }

    private var sampleLines: [StorySpeechLine] {
        (1...3).map { i in
            .init(source: UUID(), sequence: i, role: .character, speaker: "角色\(i)", text: "行\(i)", voiceID: "声\(i)")
        }
    }

    @Test func pauseSkipReplayAndLateCompletionKeepOnlyCurrentQueue() throws {
        let audio = Audio(), playback = StorySpeechPlayback(audio: audio)
        let owner = UUID(), session = UUID(), lines = sampleLines
        playback.start(owner: owner, sessionID: session, lines: lines, from: 0, readerMounted: false, active: true)
        let old = try #require(audio.finish)
        playback.pause(owner: owner)
        playback.resume(owner: owner, readerMounted: false, active: true)
        #expect(!playback.paused && audio.spoken == ["行1"])
        playback.pause(owner: owner)
        playback.skip(owner: owner)
        old()
        #expect(playback.paused && playback.position == 1 && audio.spoken == ["行1"])
        playback.resume(owner: owner, readerMounted: false, active: true)
        let late = try #require(audio.finish)
        late()
        #expect(playback.position == 2 && audio.voices == ["声1", "声2", "声3"])
        playback.start(owner: owner, sessionID: session, lines: lines, from: 0, readerMounted: false, active: true)
        late()
        #expect(playback.position == 0 && audio.spoken.last == "行1")
        playback.skip(owner: owner)
        playback.skip(owner: owner)
        audio.finish?()
        #expect(playback.owner == nil && playback.position == nil && playback.sessionID == nil)
    }

    @Test func singleAndQueueExcludeEachOtherAndBranchStopIsScoped() throws {
        let audio = Audio(), playback = StorySpeechPlayback(audio: audio)
        let queue = UUID(), single = UUID(), branch = UUID(), next = UUID()
        playback.start(owner: queue, sessionID: branch, lines: sampleLines, from: 1, readerMounted: false, active: true)
        let stale = try #require(audio.finish)
        playback.toggle(owner: single, text: "单条", voiceID: nil, readerMounted: false, active: true, sessionID: next)
        playback.stop(sessionID: branch)
        stale()
        #expect(playback.owner == single && audio.stops == 1)
        playback.start(owner: queue, sessionID: next, lines: sampleLines, from: 1, readerMounted: false, active: true)
        playback.stop(owner: single)
        #expect(playback.owner == queue && audio.spoken == ["行2", "单条", "行2"])
        playback.stop(sessionID: next)
        #expect(playback.owner == nil && audio.stops == 3)
        playback.start(owner: queue, sessionID: next, lines: sampleLines, from: 0, readerMounted: true, active: true)
        playback.start(owner: queue, sessionID: next, lines: sampleLines, from: 0, readerMounted: false, active: false)
        #expect(audio.spoken.count == 3 && playback.owner == nil)
    }

    @Test func unavailablePauseReplaysCurrentAndCancellationNeverAdvances() throws {
        let audio = Audio(), playback = StorySpeechPlayback(audio: audio)
        let owner = UUID(), branch = UUID()
        audio.pauseSupported = false
        playback.start(owner: owner, sessionID: branch, lines: sampleLines, from: 0, readerMounted: false, active: true)
        let stale = try #require(audio.cancel)
        playback.pause(owner: owner)
        playback.resume(owner: owner, readerMounted: false, active: true)
        stale()
        #expect(playback.position == 0 && audio.spoken == ["行1", "行1"])
        audio.cancel?()
        #expect(playback.owner == nil && audio.spoken.count == 2)
        playback.start(owner: owner, sessionID: branch, lines: sampleLines, from: 0, readerMounted: false, active: true)
        playback.pause(owner: owner)
        playback.resume(owner: owner, readerMounted: true, active: true)
        #expect(playback.owner == nil && audio.spoken.count == 3)
    }
}
