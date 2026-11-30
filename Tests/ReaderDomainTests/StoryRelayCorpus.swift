import Foundation
#if canImport(ReaderDomain)
import ReaderDomain
#endif

// Original, fixed before the implementation. No imported book, save or live completion.
enum StoryRelayCorpus {
    static let heard = "我听阿朔说，《雾钟校时簿》藏在木箱中。"
    static let firstScene = "阿绫还在楼下擦拭钟摆。" + heard
    static let seen = "我亲眼看见《雾钟校时簿》放在桌上。"
    static let slot = "我｜转述｜阿朔｜《雾钟校时簿》藏在木箱中"
    static let report = StoryMemoryFact(kind: "knowledge", subject: slot, value: "听闻未证", evidence: heard)
    static let sight = StoryMemoryFact(kind: "knowledge", subject: "我｜亲见｜《雾钟校时簿》放在桌上", value: "亲见", evidence: seen)
    static let edited = "我不提箱子，只请阿朔画出上次校钟的刻度。"
    static let abandoned = "我敲三下黄铜钟罩。"
    static let suggestion = "问阿朔：你是亲眼看见的，还是听别人说的？"
    static let alternative = "暂时不找《雾钟校时簿》，听阿朔把话说完。"
    static func checkManifest() throws {
        func check(_ label: String, _ text: String, _ facts: [StoryMemoryFact], _ accept: Bool) throws {
            let json = String(decoding: try JSONEncoder().encode(facts), as: UTF8.self)
            let split = StoryMemoryProtocol.split(text + StoryMemoryProtocol.marker + json)
            guard split.narration == text, accept ? split.changes == facts : split.changes == nil else {
                throw NSError(domain: "StoryRelayCorpus: " + label, code: 1)
            }
        }
        try check("heard, not verified", firstScene, [report], true)
        try check("later independent observation", seen, [sight], true)
        let third = "阿绫听阿朔转述，《雾钟校时簿》藏在木箱中。"
        try check("named listener", third, [.init(kind: "knowledge", subject: slot.replacingOccurrences(of: "我｜", with: "阿绫｜"), value: "听闻未证", evidence: third)], true)
        for (k,s,v) in [("knowledge",slot,"已知"), ("knowledge",slot,"亲见"), ("knowledge",slot.replacingOccurrences(of: "我｜", with: "阿绫｜"),"听闻未证"), ("knowledge",slot.replacingOccurrences(of: "阿朔", with: "阿绫"),"听闻未证"), ("knowledge",slot.replacingOccurrences(of: "木箱中", with: "桌上"),"听闻未证"), ("possession","雾钟校时簿","阿朔")] {
            try check("forged \(k)/\(s)/\(v)", firstScene, [.init(kind: k, subject: s, value: v, evidence: heard)], false)
        }
        try check("cannot omit", firstScene, [], false)
        for lead in ["要是", "我梦见", "他念道：“"] {
            try check("not narrated: " + lead, lead + heard + (lead.contains("“") ? "”" : ""), [report], false)
        }
        try check("open report scope", "下面是旧剧本的台词：第一场。" + heard, [report], false)
        try check("anonymous source unresolved", "有人转述，《雾钟校时簿》藏在木箱中。", [], false)
        try check("one valid row cannot hide an anonymous report", heard + "还有人转述，钟舌不见了。", [report], false)
    }
}
