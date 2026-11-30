import Foundation
#if canImport(ReaderDomain)
@testable import ReaderDomain
#endif

private struct RecallCheckFailure: Error { let label: String }

func checkStoryRecallClips() throws {
    typealias P = StoryMemoryProtocol
    typealias R = StoryRecallClips
    func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw RecallCheckFailure(label: label) }
    }
    func json(_ entity: String, _ quote: String) throws -> String {
        String(decoding: try JSONEncoder().encode([["entity":entity, "quote":quote]]), as: UTF8.self)
    }
    let quote = "阿瓷把蓝绳系在窗上。", head = "灯灭了。🌙落下。\n", entity = "阿瓷"
    let body = head + quote, raw = try json(entity, quote), offset = head.utf8.count
    let expected = [StoryRecallClip(entity: entity, quote: quote, byteStart: offset)]
    let manifest = "[]", reply = body + P.marker + manifest + R.marker + raw
    let parts = P.sections(reply)
    try check(parts.narration == body && P.split(reply).changes == [], "memory preserved")
    try check(R.validated(parts.recall, narration: body) == expected, "byte offset, not character index")
    for tail in [R.marker + raw, P.marker + manifest + R.marker + raw] {
        for end in 1...tail.count {
            try check(P.visiblePrefix(body + tail.prefix(end)) == body, "all cumulative marker/payload cuts")
        }
    }
    for marker in [P.marker, R.marker] {
        for n in 2...marker.count {
            try check(P.split(body + marker.prefix(n)).narration == body, "EOF partial header")
        }
    }
    try check(P.sections(R.marker + raw).narration.isEmpty && P.sections(String(R.marker.dropFirst()) + raw).narration.isEmpty,
              "no prose, no publishable turn")
    try check(P.visiblePrefix(body + "\n<YJ_X") == body + "\n<YJ_X", "unrelated prefix released")
    let memoryFact = StoryMemoryFact(kind: "possession", subject: "钥匙", value: "甲", evidence: "甲接过钥匙。")
    let facts = String(decoding: try JSONEncoder().encode([memoryFact]), as: UTF8.self)
    let withMemory = memoryFact.evidence + P.marker + facts
    for poison in ["\n<YJ_REC", R.marker + "broken", R.marker + String(repeating: "x", count: 8193),
                   String(R.marker.dropLast()) + "{}"] {
        let saved = P.split(withMemory + poison)
        try check(saved.narration == memoryFact.evidence && saved.changes == [memoryFact], "bad recall isolated")
    }
    for prefix in [body, body + P.marker + "not JSON"] {
        let text = prefix + R.marker + raw, s = P.sections(text)
        try check(P.split(text).changes == nil && R.validated(s.recall, narration: s.narration) == expected,
                  "missing or poisoned memory cannot license facts or poison recall")
    }
    try check((try? P.parseChanges(manifest + R.marker + raw, narration: body)) == nil, "repair remains pure JSON")
    let obj = String(raw.dropFirst().dropLast())
    var malformed: [String] = []
    malformed.append("[\(obj),\(obj)]")
    let seven = Array(repeating: obj, count: 7).joined(separator: ",")
    malformed.append("[\(seven)]")
    malformed.append(raw + " trailing")
    malformed.append(raw + R.marker + raw)
    malformed.append("[\(obj),]")
    malformed.append("[{}]")
    malformed.append("{}")
    malformed.append("[]" + String(repeating: " ", count: 8191))
    malformed.append(#"[{"entity":"阿瓷","\u0065ntity":"阿瓷","quote":"阿瓷把蓝绳系在窗上。"}]"#)
    malformed.append(raw.replacingOccurrences(of: "{", with: "{\"whoKnows\":\"我\","))
    for bad in malformed {
        try check(R.validated(bad, narration: body).isEmpty, "reject duplicate/oversize/unknown/malformed")
    }
    for forged in ["据说，" + quote, "甲说：“先等等。" + quote + "”", body + quote] {
        try check(R.validated(raw, narration: forged).isEmpty, "no fragment or ambiguous anchor")
    }
    for (name, source, proposal) in [("她们", "她们离开了。", "她们离开了。"),
                                     (entity, "阿瓷儿把门关上。", "阿瓷儿把门关上。"),
                                     ("阿遥", quote, quote), (entity, quote, "阿瓷把蓝绳系在窗上"),
                                     ("Ada", "Adaline waited.", "Adaline waited."),
                                     ("Ada", "Ada traced e\u{301}.", "Ada traced é.")] {
        try check(R.validated(try json(name, proposal), narration: source).isEmpty, "literal full token and exact sentence")
    }
    let reported = "我听阿瓷说，《潮尺录》藏在木箱中。", spoken = "阿瓷说：“门关了。”"
    for text in [reported, spoken] {
        try check(R.validated(try json(entity, text), narration: text) == [.init(entity: entity, quote: text, byteStart: 0)],
                  "mention only, attribution retained")
    }
}
