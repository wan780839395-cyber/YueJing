import Foundation

/// The suggestion tap has no send/prepare/commit outcome. Only the ordinary composer owns those actions.
public enum StoryDraftChoiceEdit: Equatable, Sendable {
    case fill(String), focus, offerAppend, ignore

    public static func decide(draft: String, choice: String, appendConfirmed: Bool = false) -> Self {
        let normalized = choice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !normalized.contains(where: \.isNewline) else { return .ignore }
        if draft.isEmpty { return .fill(normalized) }
        if draft.split(whereSeparator: \.isNewline).contains(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == normalized
        }) { return .focus }
        // The composer treats whitespace-only as empty. Preserve those bytes, even on first fill.
        guard appendConfirmed || draft.allSatisfy(\.isWhitespace) else { return .offerAppend }
        return .fill(draft + (draft.last?.isNewline == true ? "" : "\n") + normalized)
    }
}
