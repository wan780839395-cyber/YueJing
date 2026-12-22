import Foundation

extension StoryPeople {
    /// Keep ambiguous names in the matcher. Otherwise a shared long name might
    /// incorrectly resolve to somebody whose name is just its first few letters.
    struct Names {
        private(set) var owners: [String: UUID] = [:]
        private var ambiguous: Set<String> = []

        init(_ visible: [StoryCharacterVisualSheet]) {
            for sheet in visible {
                for raw in [sheet.name] + sheet.aliases {
                    let term = StoryPeople.key(raw)
                    guard !term.isEmpty else { continue }
                    if let old = owners[term], old != sheet.id { ambiguous.insert(term) }
                    else { owners[term] = sheet.id }
                }
            }
            for term in ambiguous { owners[term] = nil }
        }

        func hasAmbiguousMention(in text: String) -> Bool {
            ambiguous.contains { !Self.ranges(of: $0, in: text).isEmpty }
        }

        private static func word(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber || character == "_")
        }

        static func ranges(of term: String, in text: String) -> [Range<String.Index>] {
            guard let first = term.first, let last = term.last else { return [] }
            var results: [Range<String.Index>] = []
            var start = text.startIndex
            while start < text.endIndex, let hit = text.range(of: term, options: [.caseInsensitive, .widthInsensitive],
                                                              range: start..<text.endIndex) {
                guard hit.upperBound > start else { break }
                start = hit.upperBound
                if word(first), hit.lowerBound > text.startIndex, word(text[text.index(before: hit.lowerBound)]) { continue }
                if word(last), hit.upperBound < text.endIndex, word(text[hit.upperBound]) { continue }
                results.append(hit)
            }
            return results
        }

        func matches(in text: String) -> [(id: UUID, range: Range<String.Index>)] {
            guard !text.isEmpty else { return [] }
            let normalized = StoryPeople.key(text)
            var matches: [(id: UUID?, range: Range<String.Index>)] = []
            for key in owners.keys where normalized.contains(key) {
                for range in Self.ranges(of: key, in: text) { matches.append((owners[key], range)) }
            }
            for key in ambiguous where normalized.contains(key) {
                for range in Self.ranges(of: key, in: text) { matches.append((nil, range)) }
            }
            matches.sort { left, right in
                if left.range.lowerBound == right.range.lowerBound { return left.range.upperBound > right.range.upperBound }
                return left.range.lowerBound < right.range.lowerBound
            }
            var end = text.startIndex
            var resolved: [(UUID, Range<String.Index>)] = []
            for match in matches where match.range.lowerBound >= end {
                end = match.range.upperBound
                if let id = match.id { resolved.append((id, match.range)) }
            }
            return resolved
        }

        func active(_ people: [StoryCharacterVisualSheet], present: [String], context: String) -> Set<UUID> {
            var ids = Set(matches(in: context).map { $0.id })
            if present.isEmpty {
                for sheet in people where sheet.dossier.presence == .present { ids.insert(sheet.id) }
            } else {
                for name in present {
                    if let id = owners[StoryPeople.key(name)] { ids.insert(id) }
                }
            }
            return ids
        }
    }

    static func mentions(in sheets: [StoryCharacterVisualSheet], context: String) -> [(id: UUID, range: Range<String.Index>)] {
        Names(visible(sheets)).matches(in: context)
    }

    public static func mentionedIDs(in sheets: [StoryCharacterVisualSheet], context: String) -> Set<UUID> {
        Set(mentions(in: sheets, context: context).map { $0.id })
    }

    public static func relevant(_ sheets: [StoryCharacterVisualSheet], present: [String], context: String)
        -> [StoryCharacterVisualSheet] {
        let people = visible(sheets)
        let active = Names(people).active(people, present: present, context: context)
        return people.filter { $0.isProtagonist || active.contains($0.id) }
    }
}
