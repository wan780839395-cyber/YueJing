import Foundation

/// The reference photo identifies the person. A shot owns its current hair, costume and age.
/// Only replace a known aspect on the person it describes. Unrelated details survive a change.
enum StoryAppearance {
    private static let hair = #"青丝渐白|(?:乌黑|漆黑|雪白|银白|灰白|金黄|栗色|黑|白|乌|银|红|粉|棕|褐|灰|紫|蓝|金|青|绿)(?:色)?(?:长|短|卷|直|碎)?(?:头发|頭髮|秀发|发丝|发|髮)|青丝|华发|\b(?:jet[- ]black|black|white|silver|platinum|dark|brown|auburn|blond[e]?|red|blue|pink|golden|gr[ae]y|purple|green)(?:[- ](?:long|short|straight|curly|wavy|colou?red))?[- ](?:hair(?:ed)?|braids?|locks|tresses)\b"#
    private static let eyes = #"(?:乌黑|漆黑|金黄|黑|白|银|红|赤|棕|褐|灰|紫|蓝|碧|金|青|绿|琥珀)(?:色)?(?:双眸|眸子|眸|瞳孔|瞳|眼睛)|\b(?:black|blue|green|amber|brown|dark|gr[ae]y|red|golden|purple|violet|silver)[- ]eyes?\b"#
    private static let age = #"(?:(?:外貌|外表|看似|看上去|容貌)(?:约|为|像)?)?[零一二三四五六七八九十百千两\d]+岁|\b\d+[- ]years?[- ]old\b"#
    private static let clothes = #"(?:青|蓝|黑|白|红|朱|紫|灰|银|金|绿|黄|青绿|墨绿|玄|雪白|深蓝|深红|淡蓝)(?:色)?(?:长|短|道|丝|纱|锦|棉|皮|轻|重)?(?:衣袍|长袍|衣裙|裙衫|长裙|衣|衫|袍|裙|甲)|\b(?:black|blue|white|green|red|yellow|silver|purple|golden|gr[ae]y)(?:[- ](?:silk|long|short|embroidered|linen|velvet|satin|daoist))*[- ](?:cloak|robe[s]?|dress|gown|shirt|armou?r)\b"#
    private static let gender = #"\b(?:woman|man|male|female|boy|girl)\b|[男女](?:性|子|孩|生|人|士|修)"#
    // Single-character values only describe gender after an explicit label.
    // Leave wardrobe, disguises, names and unlabelled letters untouched.
    private static let genderLabel = #"(?:性[别別]|\b(?:gender|sex))\s*(?:[:：=＝]|为|為|是)\s*([男女mf])(?=$|[\s,，。;；、|/）)\]】])"#
    private static let identityGender = try? NSRegularExpression(pattern: genderLabel + "|" + gender, options: .caseInsensitive)
    private static let asFemale = [
        "man":"woman", "male":"female", "boy":"girl", "m":"F", "男":"女", "男性":"女性",
        "男子":"女子", "男孩":"女孩", "男生":"女生", "男人":"女人", "男士":"女士", "男修":"女修"
    ]
    private static let asMale = [
        "woman":"man", "female":"male", "girl":"boy", "f":"M", "女":"男", "女性":"男性",
        "女子":"男子", "女孩":"男孩", "女生":"男生", "女人":"男人", "女士":"男士", "女修":"男修"
    ]
    private static let rules: [(StoryPersonField, NSRegularExpression)] = {
        let patterns: [(StoryPersonField, String)] = [(.hairColor, hair), (.eyeColor, eyes), (.apparentAge, age)]
        return patterns.compactMap { entry in
            guard let regex = try? NSRegularExpression(pattern: entry.1, options: .caseInsensitive) else { return nil }
            return (entry.0, regex)
        }
    }()

    static func facets(in appearance: String) -> [String: String] {
        guard !appearance.isEmpty else { return [:] }
        var values = [String: String]()
        for (field, rule) in rules {
            let matches = rule.matches(in: appearance, range: NSRange(appearance.startIndex..., in: appearance))
            if let last = matches.last, let range = Range(last.range, in: appearance) {
                values[field.rawValue] = String(appearance[range])
            }
        }
        return values
    }

    static func updating(_ previous: String, with incoming: String, dossier: StoryPersonDossier) -> String {
        let changes = facets(in: incoming)
        let attributes = changes.merging(values(dossier)) { _, current in current }
        var result = replacing(previous, attributes: attributes)
        let addition = replacing(incoming, attributes: attributes)
        for item in addition.components(separatedBy: CharacterSet(charactersIn: ",，;；")) {
            let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, !result.localizedCaseInsensitiveContains(token) else { continue }
            result += (result.isEmpty ? "" : ", ") + token
        }
        return result
    }

    // Legacy notes may mix clothing and identity in one sentence. Once a separate
    // outfit is known, let that field (or this shot's override) supply the costume.
    private static let mixedCostume = try? NSRegularExpression(
        pattern: #"(?:身穿|身着|穿着|穿|披着|\b(?:wearing|in)\s+(?:an?\s+|the\s+)?)?(?:"# + clothes + ")",
        options: .caseInsensitive)

    static func identityTraits(_ raw: String, dossier: StoryPersonDossier, separateOutfit: Bool) -> String {
        let cleaned = replacing(raw, attributes: values(dossier))
        guard separateOutfit, let mixedCostume else { return cleaned }
        return replace(mixedCostume, in: cleaned, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: ",，、;； ·").union(.whitespacesAndNewlines))
    }

    // Older cards often stored wardrobe and props in their free-text face
    // description. Strip those clauses only from the optional identity hint.
    private static let wardrobeOrProp = try? NSRegularExpression(
        pattern: #"身穿|身着|穿着|披着|衣着|佩戴|佩有|腰牌|肩章|随身携带|手持|\b(?:wears?|wearing|clad in|carrying|holding|badge|uniform)\b"#,
        options: .caseInsensitive)

    private static func faceTraits(_ sheet: StoryCharacterVisualSheet) -> String {
        let parts = sheet.appearanceTokens.components(separatedBy: CharacterSet(charactersIn: ",，、。;；|·\n"))
        let stable = parts.filter { clause in
            let range = NSRange(clause.startIndex..., in: clause)
            return wardrobeOrProp?.firstMatch(in: clause, range: range) == nil &&
                   clothing?.firstMatch(in: clause, range: range) == nil
        }
        return identityTraits(stable.joined(separator: ", "), dossier: sheet.dossier, separateOutfit: true)
    }

    /// A direct shot keeps the prose verbatim. Drop conflicting traits from the
    /// optional identity hint instead of replacing a word in dialogue or narration.
    static func directIdentity(_ sheet: StoryCharacterVisualSheet, overriding local: Set<String>) -> String {
        guard sheet.dossier.isKnown else { return "" }
        var fields: [StoryPersonField] = [.gender, .species, .face, .body, .skin, .marks]
        for field in [StoryPersonField.hairColor, .eyeColor, .apparentAge] where !local.contains(field.rawValue) {
            fields.append(field)
        }
        var traits = [faceTraits(sheet)]
        traits += fields.map { sheet.dossier[$0] }
        var seen = Set<String>()
        var result = [sheet.name]
        for trait in traits {
            var item = trait
            for (field, regex) in rules where local.contains(field.rawValue) {
                item = replace(regex, in: item, with: "")
            }
            item = item.trimmingCharacters(in: CharacterSet(charactersIn: ",，、;； ·").union(.whitespacesAndNewlines))
            if !item.isEmpty, seen.insert(item).inserted { result.append(item) }
        }
        return result.joined(separator: " · ")
    }

    static func description(of sheet: StoryCharacterVisualSheet, sceneCostume: Bool = false) -> String {
        let dossier = sheet.dossier
        guard dossier.isKnown else { return "" }
        let separate = sceneCostume || !sheet.outfitTokens.isEmpty
        let corrected = identityTraits(sheet.appearanceTokens, dossier: dossier, separateOutfit: separate)
        var parts = corrected.isEmpty ? [] : [corrected]
        let fields: [StoryPersonField] = [.gender, .species, .face, .body, .skin, .hairColor, .eyeColor,
                                          .marks, .hairstyle, .accessories, .injuries, .condition]
        for field in fields + [dossier.apparentAge.isEmpty ? .age : .apparentAge] {
            let value = identityTraits(dossier[field], dossier: dossier, separateOutfit: separate)
            if !value.isEmpty, !corrected.localizedCaseInsensitiveContains(value) {
                parts.append("\(field.title) \(value)")
            }
        }
        return parts.joined(separator: ", ")
    }

    private static let modifier = try? NSRegularExpression(
        pattern: [hair, eyes, age, clothes, gender].joined(separator: "|"), options: .caseInsensitive)
    private static let clothing = try? NSRegularExpression(pattern: clothes, options: .caseInsensitive)

    /// "黑发男子林月" and "a black-haired man named Lian" attach their modifiers
    /// to the following name. Stop at verbs, punctuation and spatial relations.
    private static func subjectStart(in text: String, between range: Range<String.Index>) -> String.Index {
        guard !range.isEmpty, let modifier else { return range.upperBound }
        var start = range.upperBound
        for match in modifier.matches(in: text, range: NSRange(range, in: text)).reversed() {
            guard let word = Range(match.range, in: text) else { break }
            let link = text[word.upperBound..<start].trimmingCharacters(in: .whitespaces).lowercased()
            guard link.isEmpty || ["的", "的那位", "名叫", "名为", "named", "called"].contains(link) else { break }
            start = word.lowerBound
        }
        return start
    }

    private static func describe(_ source: Substring, person: StoryCharacterVisualSheet) -> String {
        var clause = replacing(String(source), attributes: values(person.dossier))
        if person.outfitConfirmedTurn != nil, !person.outfitTokens.isEmpty, let clothing {
            clause = replace(clothing, in: clause, with: person.outfitTokens)
        }
        return clause
    }

    /// An encounter or an accompanying person ends the named subject's description.
    /// A conjunction on its own can still introduce the subject's own hair or clothes.
    private static let subjectBoundary: NSRegularExpression? = {
        let traits = [hair, eyes, age, clothes].joined(separator: "|")
        let pattern = [
            #"[。！？!?\n;；]|\.(?=\s|$)"#,
            #"旁边|身边|对面|看着|望向|身旁|面前|走向|抱住|遇见|遇到|碰见|邂逅|并肩|并排"#,
            #"的(?:妹妹|姐姐|兄弟|父亲|母亲|孩子|儿子|女儿|家人)"#,
            #"(?:和|与|跟|同)\s*(?:另|那|这)?(?:一|两)?(?:位|名|个)?(?:(?:身穿|身着|留着)?(?:\#(traits))的?\s*)*(?:[男女](?:性|子|孩|生|人|士|修)|少[男女]|青年|老人|同伴|旅人|陌生人|路人|侍卫|剑客)"#,
            #"\b(?:beside|alongside|opposite|behind|between|facing|towards?|watching|meets?|meeting|met|encounter(?:s|ed|ing)?|side[- ]by[- ]side|and\s+(?:a|an|the|another))\b"#,
            #"\b(?:with|and)\s+(?:(?:a|an|the|another|her|his|their)\s+)?(?:(?:\#(traits)|young|old|tall|short|elderly)\s+)*(?:m[ae]n|wom[ae]n|boys?|girls?|person|people|strangers?|companions?|travel{1,2}ers?|guards?)\b"#,
            #"['’]s\s+(?:sister|brother|father|mother|child|son|daughter)"#
        ].joined(separator: "|")
        return try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()

    private struct Subject {
        let id: UUID
        let name: Range<String.Index>
        let clause: Range<String.Index>
    }

    /// Resolve the boundaries once for every person in the shot. Both paths use
    /// identical subject ownership, including adjectives preceding a name.
    private static func subjects(in text: String, matching sheets: [StoryCharacterVisualSheet]) -> [Subject] {
        guard !sheets.isEmpty else { return [] }
        let hits = StoryPeople.mentions(in: sheets, context: text)
        let starts = hits.indices.map { index in
            let prior = index == 0 ? text.startIndex : hits[index - 1].range.upperBound
            return subjectStart(in: text, between: prior..<hits[index].range.lowerBound)
        }
        var result = [Subject]()
        var cursor = text.startIndex
        for (index, hit) in hits.enumerated() {
            guard hit.range.lowerBound >= cursor else { continue }
            let next = index+1 < hits.count ? starts[index+1] : text.endIndex
            let tail = NSRange(hit.range.upperBound..<next, in: text)
            let boundary = subjectBoundary?.firstMatch(in: text, range: tail)
            let end = boundary.flatMap { Range($0.range, in: text)?.lowerBound } ?? next
            result.append(.init(id: hit.id, name: hit.range, clause: starts[index]..<end))
            cursor = end
        }
        return result
    }

    static func directIdentities(in text: String, matching sheets: [StoryCharacterVisualSheet], viewpoint: UUID?) -> [String] {
        guard !sheets.isEmpty else { return [] }
        var changes = [UUID: Set<String>]()
        if sheets.count == 1, let only = sheets.first {
            changes[only.id] = Set(facets(in: text).keys)
        } else {
            var cast = sheets
            if let viewpoint, let index = cast.firstIndex(where: { $0.id == viewpoint }) {
                cast[index].aliases.append(contentsOf: ["你", "you"])
            }
            for subject in subjects(in: text, matching: cast) {
                let left = text[subject.clause.lowerBound..<subject.name.lowerBound]
                let right = text[subject.name.upperBound..<subject.clause.upperBound]
                let local = facets(in: String(left) + " " + String(right))
                changes[subject.id, default: []].formUnion(local.keys)
            }
        }
        return sheets.map { sheet in
            let role = sheet.id == viewpoint ? "叙述中的「你」 · " : ""
            return role + directIdentity(sheet, overriding: changes[sheet.id] ?? [])
        }
    }

    static func correct(_ text: String, matching sheets: [StoryCharacterVisualSheet]) -> String {
        guard !sheets.isEmpty else { return text }
        let owners = Dictionary(sheets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var output = "", cursor = text.startIndex
        for subject in subjects(in: text, matching: sheets) {
            guard let sheet = owners[subject.id] else { continue }
            let start = subject.clause.lowerBound, end = subject.clause.upperBound
            output.append(contentsOf: text[cursor..<start])
            output += describe(text[start..<subject.name.lowerBound], person: sheet)
            output.append(contentsOf: text[subject.name])
            output += describe(text[subject.name.upperBound..<end], person: sheet)
            cursor = end
        }
        output.append(contentsOf: text[cursor...])
        return output
    }

    private static func values(_ dossier: StoryPersonDossier) -> [String: String] {
        var result = [String: String]()
        for field in [StoryPersonField.hairColor, .eyeColor, .apparentAge, .gender] where !dossier[field].isEmpty {
            result[field.rawValue] = dossier[field]
        }
        if dossier.apparentAge.isEmpty, !dossier.age.isEmpty { result["apparentAge"] = dossier.age }
        return result
    }

    private static func replacing(_ source: String, attributes: [String: String]) -> String {
        guard !source.isEmpty, !attributes.isEmpty else { return source }
        var text = source
        for (field, rule) in rules {
            guard var value = attributes[field.rawValue], !value.isEmpty else { continue }
            if field == .apparentAge, value.allSatisfy(\.isNumber) { value += "岁" }
            if field == .hairColor, !value.contains("发"), !value.contains("髮"), !value.localizedCaseInsensitiveContains("hair"),
               !value.contains("丝") { value += value.unicodeScalars.allSatisfy(\.isASCII) ? " hair" : "发" }
            if field == .eyeColor, !value.contains("瞳"), !value.contains("眸"), !value.contains("眼"),
               !value.localizedCaseInsensitiveContains("eye") { value += value.unicodeScalars.allSatisfy(\.isASCII) ? " eyes" : "眼睛" }
            text = replace(rule, in: text, with: value)
        }
        if let value = attributes["gender"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let identityGender {
            let pairs: [String: String]
            if asMale[value] != nil { pairs = asFemale }
            else if asFemale[value] != nil { pairs = asMale }
            else { return text }
            let matches = identityGender.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for hit in matches.reversed() {
                let labelValue = hit.range(at: 1)
                let wordRange = labelValue.location == NSNotFound ? hit.range : labelValue
                guard let range = Range(wordRange, in: text), let word = pairs[text[range].lowercased()] else { continue }
                text.replaceSubrange(range, with: word)
            }
        }
        return text
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with replacement: String) -> String {
        guard text != replacement else { return text }
        let whole = NSRange(text.startIndex..., in: text)
        guard !replacement.isEmpty, let first = text.range(of: replacement, options: .literal) else {
            return regex.stringByReplacingMatches(in: text, range: whole,
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        // A confirmed value can itself contain one or more matches, e.g. "黑发间掺了几缕白发".
        // Keep those spans verbatim when normalizing another mention in the same shot.
        var confirmed: Range<String.Index>? = first
        var cursor = text.startIndex
        var output = ""
        for match in regex.matches(in: text, range: whole) {
            guard let range = Range(match.range, in: text) else { continue }
            while let span = confirmed, span.upperBound <= range.lowerBound {
                confirmed = text.range(of: replacement, options: .literal, range: span.upperBound..<text.endIndex)
            }
            if let span = confirmed, span.lowerBound <= range.lowerBound, range.upperBound <= span.upperBound {
                continue
            }
            output.append(contentsOf: text[cursor..<range.lowerBound])
            output += replacement
            cursor = range.upperBound
        }
        output.append(contentsOf: text[cursor...])
        return output
    }
}
