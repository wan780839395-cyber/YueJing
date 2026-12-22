import Foundation
import Testing
@testable import ReaderDomain

// Original counterfactuals. Same prose, different reader; same cue, different final beat.
func checkStoryPerspectiveProjection() throws {
    let deed = "甲把地图交给乙。", rumor = "阿宁说：“听说明早要封馆。丙拿着钥匙。”"
    let fact = StoryMemoryFact(kind: "possession", subject: "地图", value: "乙", evidence: deed)
    for mixed in [rumor + deed, deed + rumor] {
        #expect(StoryMemoryProtocol.pendingFacts(mixed) == [fact])
        #expect(StoryMemoryProtocol.split(mixed + StoryMemoryProtocol.marker + "[]").changes == nil)
    }
    for unsafe in [rumor, rumor + "如果" + deed, deed + String(rumor.dropLast()), rumor + deed + "这是梦。"] {
        #expect(StoryMemoryProtocol.pendingFacts(unsafe).isEmpty)
    }
    let named = "纪弦听阿瓷说，今天的潮牌还没挂出来。"
    let question = "问阿瓷：你是亲眼看见的，还是听别人说的？"
    func actions(_ scene: String, _ player: String = "纪弦") -> [String] {
        StoryActionSuggestions.choices(for: scene, player: player)
    }
    #expect(actions(named + "钟响了。") == [question])
    #expect(actions(named + "钟响了。", "阿绫").isEmpty)
    #expect(StoryMemoryProtocol.localProposal(named) == nil) // admissible question ≠ verified proposition
    #expect(actions(named + "阿瓷离开了。").isEmpty)
    #expect(actions(named + "我亲眼看见潮牌挂在廊下。").isEmpty) // don't resurrect a superseded lead
    for frame in ["如果天黑。", "她接着念道：第一段。", "她梦见了第二天。", "纸条上写着：\n"] {
        #expect(actions(frame + named).isEmpty)
    }
    #expect(actions("“" + named + "”钟响了。").isEmpty)
    #expect(actions("我叫阿绫。我听阿瓷说，今天的潮牌还没挂出来。").isEmpty)
    #expect(actions("我没有听阿瓷说，今天的潮牌还没挂出来。").isEmpty)
    let conflicting = "阿绫听阿瓷说，匣底另有夹层。" + named
    #expect(actions(conflicting) == [question])
    #expect(!actions(conflicting).joined().contains("夹层"))
    let privateRows = [StoryBriefEntry(.characterKnowledge, "刻痕在左页", "转述", sequence: 1, holder: "纪弦"),
                       StoryBriefEntry(.characterKnowledge, "页脚有朱砂", "亲见", sequence: 2, holder: "阿绫")]
    let memory = StorySceneMemory(entries: privateRows, revision: 2)
    for (role, own, other) in [("纪弦", "刻痕在左页", "页脚有朱砂"), ("阿绫", "页脚有朱砂", "刻痕在左页")] {
        let parts = memory.text(for: role).components(separatedBy: "其他人物的执笔参考")
        try #require(parts.count == 2)
        #expect(parts[0].contains(own) && !parts[0].contains(other))
        #expect(parts[1].contains(other) && !parts[1].contains(own))
    }
    #expect(actions(String(repeating: "钟响了。", count: 1500) + named) == [question])
    let option = String(repeating: "继续", count: 401)
    #expect(actions(String(repeating: "夜", count: 50_000) + "\n<options>\n1. " + option + "\n</options>") == [option])
}

func checkStoryDraftChoiceEditing() throws {
    let choice = "先敲一下窗棂。", original = "  停笔 \r\n"
    #expect(StoryDraftChoiceEdit.decide(draft: "", choice: choice) == .fill(choice))
    #expect(StoryDraftChoiceEdit.decide(draft: original, choice: choice) == .offerAppend)
    let added = StoryDraftChoiceEdit.decide(draft: original, choice: choice, appendConfirmed: true)
    guard case let .fill(text) = added else { Issue.record("Explicit append did not return an editable draft"); return }
    #expect(Array(text.utf8) == Array((original + choice).utf8))
    #expect(StoryDraftChoiceEdit.decide(draft: text, choice: choice, appendConfirmed: true) == .focus)
    #expect(StoryDraftChoiceEdit.decide(draft: text, choice: "\n") == .ignore)
    #expect(StoryDraftChoiceEdit.decide(draft: "甲手写的", choice: choice, appendConfirmed: true) == .fill("甲手写的\n" + choice))
}
