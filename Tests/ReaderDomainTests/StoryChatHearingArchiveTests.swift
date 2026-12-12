import CryptoKit
import Foundation
import Testing
@testable import ReaderDomain

struct StoryChatHearingArchiveTests {
    private func configuration() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "fixture")
    }

    private func scene(_ f: EPUBLibraryFixture) async throws -> StorySession {
        var cast = StoryCast(playerName: "访客", characterName: "同名")
        cast.add(.init(name: "同名"))
        var silent = StoryCastMember(name: "离场")
        silent.isPresent = false
        silent.modelProfileID = UUID()
        silent.speechVoiceID = "DEVICE_ONLY"
        cast.add(silent)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
            profile: cast.applying(to: .init()), title: "同名")
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "ORIGINAL_INPUT",
                                                               configuration: configuration())
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "ORIGINAL_REPLY" }
        var plan = try await f.service.storyHearingPlan(for: room)
        let player = try #require(plan.lines.first { $0.isUser })
        let reply = try #require(plan.lines.first { !$0.isUser })
        let other = try #require(plan.members.dropFirst().first)
        plan.setHearing(.absent, for: other.id, at: player)
        plan.setHearing(.report("ONLY_REPORT"), for: other.id, at: reply)
        plan.setHearing(.report("SILENT_REPORT"), for: silent.id, at: player)
        _ = try await f.service.saveStoryHearing(plan)
        return room
    }

    @Test func indexedRosterSeparatesSameNamesAndRestoresSilentMembersWithFreshIDs() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let file = try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        let text = String(decoding: file, as: UTF8.self)
        let original = try #require(room.profile?.cast)
        #expect(!text.contains("DEVICE_ONLY") && !text.contains(room.id.uuidString))
        #expect(original.members.allSatisfy { !text.contains($0.id.uuidString) })
        let source = try StoryChatJSONL.inspect(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
        let preview = try #require(source.hearingPreview)
        #expect(preview.names == ["同名", "同名", "离场"])
        #expect(preview.reports == 2 && preview.absent == 1 && preview.unassigned == 0)
        let imported = try await f.store.importStoryChat(source, title: "副本", restoreHearing: true)
        let copy = try #require(imported.profile?.cast)
        try #require(copy.members.count == 3)
        #expect(copy.members.map(\.isPresent) == [true, true, false])
        #expect(copy.members.allSatisfy { $0.modelProfileID == nil && $0.speechVoiceID == nil })
        #expect(Set(copy.members.map(\.id)).isDisjoint(with: original.members.map(\.id)))
        let fresh = try LibraryStore(root: f.managed)
        let row = try #require(try await fresh.storyTurns(sessionID: imported.id).last)
        #expect(row.speakerID == copy.members[0].id && imported.heardTurn(row) == row)
        let witness = try #require(imported.selectingGroupMember(copy.members[1].id))
        #expect(witness.heardTurn(row).userText == nil)
        #expect(witness.heardTurn(row).assistantText == "【转述，非亲历】ONLY_REPORT")
        #expect(row.envelope?.userHearing?[copy.members[2].id.uuidString] == .report("SILENT_REPORT"))
    }

    @Test func ordinaryImportAndReexportNeverCarryTheHearingManifestOrReportText() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let file = try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        let source = try StoryChatJSONL.inspect(file)
        #expect(source.containsHearingArchive)
        let plain = try await f.store.importStoryChat(source, title: "普通")
        let first = try #require(try await f.store.storyTurns(sessionID: plain.id).first)
        #expect(first.envelope?.userHearing == nil && first.envelope?.replyHearing == nil)
        let restored = try await f.store.importStoryChat(source, title: "还原", restoreHearing: true)
        for chat in [room, plain, restored] {
            let metadata = try await f.store.storyTavernMetadata(sessionID: chat.id)
            #expect(!String(decoding: metadata.json, as: UTF8.self).contains("REPORT"))
            for mode in [StoryChatExportMode.complete, .visibleDialogue] {
                let data = try await f.store.exportStoryChat(sessionID: chat.id, mode: mode)
                let text = String(decoding: data, as: UTF8.self)
                #expect(!text.contains(StoryChatHearingArchive.key) && !text.contains("REPORT"))
                #expect(text.contains("ORIGINAL_INPUT") && text.contains("ORIGINAL_REPLY"))
            }
        }
    }

    @Test func swipesAndRewrittenActionsKeepSeparateRulesWithoutOriginalExtensionData() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"访客","character_name":"船家","chat_metadata":{"token":"NEVER_COPY","variables":{"key":"NEVER_COPY"}}}
        {"name":"访客","is_user":true,"mes":"坐船","variables":[{"auth":"NEVER_COPY"}]}
        {"name":"船家","mes":"走","swipes":["走","等"],"swipe_id":0,"extra":{"secret":"NEVER_COPY"},"swipe_info":[{},{"opaque":"NEVER_COPY"}]}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "入港")
        let id = try #require(room.speakerID)
        var initial = try await f.service.storyHearingPlan(for: room)
        for line in initial.lines { initial.setHearing(line.isUser ? .absent : .report("启程"), for: id, at: line) }
        let first = try #require(try await f.service.saveStoryHearing(initial).last)
        _ = try await f.service.selectStoryReply(1, sessionID: room.id, expected: first)
        var other = try await f.service.storyHearingPlan(for: room)
        let reply = try #require(other.lines.first { !$0.isUser })
        other.setHearing(.absent, for: id, at: reply)
        let second = try #require(try await f.service.saveStoryHearing(other).last)
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "步行",
            configuration: configuration(), preset: nil, replacingLatestTurnID: second.id)
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "向北" }
        var changed = try await f.service.storyHearingPlan(for: room)
        let player = try #require(changed.lines.first { $0.isUser })
        changed.setHearing(.report("上岸"), for: id, at: player)
        _ = try await f.service.saveStoryHearing(changed)
        let file = try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        #expect(!String(decoding: file, as: UTF8.self).contains("NEVER_COPY"))
        let copy = try await f.store.importStoryChat(StoryChatJSONL.inspect(file), title: "渡口", restoreHearing: true)
        let walking = try #require(try await f.store.storyTurns(sessionID: copy.id).first)
        #expect(walking.action == "步行" && copy.heardTurn(walking).userText == "【转述，非亲历】上岸")
        let leaving = try await f.service.selectStoryReply(0, sessionID: copy.id, expected: walking)
        #expect(leaving.action == "坐船" && copy.heardTurn(leaving).userText == nil)
        #expect(copy.heardTurn(leaving).assistantText == "【转述，非亲历】启程")
        let waiting = try await f.service.selectStoryReply(1, sessionID: copy.id, expected: leaving)
        #expect(waiting.narration == "等" && copy.heardTurn(waiting).isSystem)
    }

    @Test func standaloneLinesKeepBoundariesAndHiddenNotesStayHidden() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        var tip = try await f.store.storyTurns(sessionID: room.id).last
        for kind in [StoryMessageKind.user, .assistant, .narrator, .ooc, .system] {
            tip = try await f.service.writeStoryMessage(kind.rawValue, kind: kind, session: room, after: tip)
        }
        let file = try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        let copy = try await f.store.importStoryChat(StoryChatJSONL.inspect(file), title: "行界", restoreHearing: true)
        let turns = try await f.store.storyTurns(sessionID: copy.id)
        #expect(turns.map(\.messageKind) == [.pair, .user, .assistant, .narrator, .ooc, .system])
        #expect(turns.last?.isSystem == true)
        let preview = try await f.service.storyHearingPlan(for: copy)
        #expect(!preview.lines.contains { $0.turn.isSystem })
    }

    @Test func changedTranscriptOrManifestCannotRestoreAndNeverPublishesAPartialBranch() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let file = try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        let original = try StoryChatJSONL.inspect(file)
        let text = String(decoding: file, as: UTF8.self)
        let before = try await f.store.storySessions()
        for marker in ["ORIGINAL_REPLY", "ORIGINAL_INPUT", "ONLY_REPORT", "离场"] {
            let corrupted = Data(text.replacingOccurrences(of: marker, with: "CHANGED").utf8)
            let preview = try StoryChatJSONL.inspect(corrupted)
            #expect(preview.containsHearingArchive && preview.hearingPreview == nil)
            await #expect(throws: StoryTurnError.self) {
                try await f.store.importStoryChat(preview, title: "过期", restoreHearing: true)
            }
        }
        await #expect(throws: StoryTurnError.self) {
            try await f.store.importStoryChat(original, title: "名单不一致", cast: room.profile?.cast, restoreHearing: true)
        }
        #expect(try await f.store.storySessions() == before)
    }

    @Test func validDigestDoesNotBypassStructuralChecksOrGuessARemovedMember() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let file = try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        let rows: [Data.SubSequence] = file.split(separator: UInt8(10))
        var header = try StoryChatJSONL.object(rows.first)
        let field = try #require(header.removeValue(forKey: StoryChatHearingArchive.key) as? [String: Any])
        var manifest = try #require(field["manifest"] as? [String: Any])
        manifest["current"] = -1
        var signed = try StoryChatJSONL.bytes(["header": header, "manifest": manifest])
        for row in rows.dropFirst() { signed.append(10); signed.append(row) }
        let digest = Data(SHA256.hash(data: signed)).base64EncodedString()
        header[StoryChatHearingArchive.key] = ["manifest": manifest, "sha256": digest] as [String: Any]
        var malformed = try StoryChatJSONL.bytes(header)
        for row in rows.dropFirst() { malformed.append(10); malformed.append(row) }
        let parsed = try StoryChatJSONL.inspect(malformed)
        #expect(parsed.containsHearingArchive && parsed.hearingPreview == nil)

        var cast = try #require(room.profile?.cast)
        let named = try #require(cast.members.dropFirst().first)
        cast.removeMember(id: named.id)
        _ = try await f.store.updateStoryProfile(sessionID: room.id, profile: cast.applying(to: .init()))
        await #expect(throws: StoryTurnError.self) {
            try await f.store.exportStoryChat(sessionID: room.id, mode: .withHearing)
        }
        let plain = try await f.store.exportStoryChat(sessionID: room.id)
        #expect(!String(decoding: plain, as: UTF8.self).contains("ONLY_REPORT"))
    }
}
