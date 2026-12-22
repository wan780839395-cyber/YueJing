import Foundation

// A small affirmative language, not an extractor for free-form dialogue. Both memory
// and the optional affordance use the same role bindings; nothing here sends or stores an action.
struct StorySourcedClause {
    let listener: String
    let speaker: String?
    let item: String
    let proposition: String
    let evidence: String

    var fact: StoryMemoryFact {
        let fields = speaker.map { [listener, "转述", $0, proposition] } ?? [listener, "亲见", proposition]
        return .init(kind: "knowledge", subject: fields.joined(separator: "｜"),
                     value: speaker == nil ? "亲见" : "听闻未证", evidence: evidence)
    }

    private static let person = #"(我|[甲乙丙丁]|阿[\p{Han}])"#
    private static let claim = #"(《[\p{Han}]{1,20}》|钥匙|信件|地图|账本)(藏在|放在|位于|在)(桌上|木箱中|码头|南门|北门)"#
    private static let report = try? NSRegularExpression(pattern: "\\A" + person + "听" + person + "(?:说|转述)，" + claim + "。\\z")
    private static let sight = try? NSRegularExpression(pattern: "\\A" + person + "亲眼看见" + claim + "。\\z")
    static func parse(_ sentence: String) -> Self? {
        guard sentence.utf8.count <= 384 else { return nil }
        let range = NSRange(sentence.startIndex..., in: sentence), ns = sentence as NSString
        for (regex, isReport) in [(report, true), (sight, false)] {
            guard let match = regex?.firstMatch(in: sentence, range: range) else { continue }
            func field(_ n: Int) -> String { ns.substring(with: match.range(at: n)) }
            let listener = field(1), source = isReport ? field(2) : nil, i = isReport ? 3 : 2
            guard source != listener else { return nil }
            return Self(listener: listener, speaker: source, item: field(i), proposition: field(i) + field(i+1) + field(i+2), evidence: sentence)
        }
        return nil
    }
}

extension StoryActionSuggestions {
    /// A first-person book excerpt is not automatically the player's point of view.
    public static func openingChoices(for session: StorySession) -> [String] {
        let name = session.roleName
        guard session.roleKind == .canon, (1...12).contains(name.count),
              name.range(of: #"\A[\p{Han}]+\z"#, options: .regularExpression) != nil,
              session.opening.hasPrefix("我叫" + name + "。") else { return [] }
        return choices(for: session.opening, player: name)
    }
}
