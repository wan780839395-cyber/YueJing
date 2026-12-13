import Foundation

public extension StoryPresetScheduledTask {
    /// An imported schedule can run local hooks. Calling a model on a timer is
    /// an independent setting that only the device owner can enable locally.
    var permitsScheduledModelCall: Bool {
        automaticModelCallsAllowed && (!requiresModelBinding || assignedProfileID != nil)
    }

    /// The declared startup route only. The host also checks enablement, model
    /// consent and whether this script is handled by a native hook instead.
    var startsBrowserWithHost: Bool {
        usesBrowserHost && (helperScriptJSON != nil || presetStart ||
            (!buttonActivated && ["chat_changed", "plugin_init", "app_ready"].contains(triggerTiming)))
    }

    /// A helper may carry the same interval metadata as a scheduled task,
    /// but the browser never dispatches it from the periodic queue.
    var messageInterval: StoryPresetInterval? {
        guard !buttonActivated, helperScriptJSON == nil || !usesBrowserHost else { return nil }
        return StoryPresetInterval(self)
    }

    /// Correct timing without replacing the script, its template, the user's model
    /// selection, or any authorization. Helper lifecycle hooks are not timers.
    func correctingSchedule(every interval: Int, floor: String, timing: String) -> Self? {
        guard interval > 0, helperScriptJSON == nil, !buttonActivated, !hasLiteralNativeHook,
              usesBrowserHost || !scaffold.isEmpty else { return nil }
        var changed = self
        changed.interval = interval
        changed.floorType = floor
        changed.triggerTiming = timing
        guard StoryPresetInterval(changed) != nil else { return nil }
        return changed
    }

    /// Check only events introduced by the just-committed turn. A user/assistant pair can
    /// straddle an interval boundary. A hidden message or a disabled task cannot trigger it.
    func isDue(after turns: [StoryTurn]) -> Bool {
        guard let last = turns.last, !last.isSystem, !disabled, autoEnabled,
              !requiresModelBinding || (assignedProfileID != nil && automaticModelCallsAllowed),
              let schedule = messageInterval else { return false }
        var prior = 0
        for turn in turns.dropLast() where !turn.isSystem {
            if schedule.countsUser && turn.userText != nil { prior += 1 }
            if schedule.countsReply && turn.assistantText != nil { prior += 1 }
        }
        return schedule.matches(previous: prior, user: last.userText != nil, reply: last.assistantText != nil)
    }
}

/// The inspector and the committed-turn scheduler use the same interval predicate.
/// Only the number of already counted messages matters, never their contents.
public struct StoryPresetInterval: Sendable, Equatable {
    public let interval: Int
    public let countsUser: Bool
    public let countsReply: Bool
    public let timing: String

    public init?(_ task: StoryPresetScheduledTask) {
        guard task.interval > 0 else { return nil }
        interval = task.interval
        let timing = task.triggerTiming.lowercased()
        self.timing = timing
        guard ["any_message", "after_ai", "after_assistant", "after_user"].contains(timing) else { return nil }
        switch task.floorType.lowercased() {
        case "all", "both", "message", "":
            countsUser = timing != "after_ai" && timing != "after_assistant"
            countsReply = timing != "after_user"
        case "player", "user", "human": countsUser = true; countsReply = false
        case "ai", "assistant", "char", "character": countsUser = false; countsReply = true
        default: return nil
        }
        guard (countsUser && ["any_message", "after_user"].contains(timing))
                || (countsReply && timing != "after_user") else { return nil }
    }

    public func matches(previous: Int, user: Bool, reply: Bool) -> Bool {
        guard previous >= 0 else { return false }
        var position = previous % interval
        if user && countsUser {
            position = (position + 1) % interval
            if ["any_message", "after_user"].contains(timing) && position == 0 { return true }
        }
        return reply && countsReply && timing != "after_user" && position == interval - 1
    }
}

extension StoryPresetEntry {
    func resolvedTemplate(for session: StorySession, markup: StoryPresetMarkup? = nil) -> (text: String, original: String) {
        let text = markup?.template(for: self) ?? StoryCatGodMarkup.stripped(content)
        let card = session.speakerCard
        let override: String
        switch identifier {
        case "main": override = card?.systemPrompt ?? ""
        case "jailbreak": override = card?.postHistoryInstructions ?? ""
        default: return (text, "")
        }
        guard session.isPureTavern else { return (text, override) }
        guard !forbidOverrides, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (text, "") }
        return (override, text)
    }
}

extension StoryPresetChatFormat {
    func openingPrompt(isGroup: Bool) -> String? {
        isGroup ? (newGroupChatPrompt ?? newChatPrompt) : newChatPrompt
    }

    /// A marker represents the entire ordered set of entries before or after a card.
    /// Substitute {0} once per occurrence. Payload braces are never parsed a second time.
    func formatWorldRows(_ rows: [StoryModelMessage]) -> [StoryModelMessage] {
        guard let first = rows.first, let wiFormat,
              !wiFormat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              wiFormat != "{0}" else { return rows }
        let text = rows.map(\.content).joined(separator: "\n")
        guard !text.isEmpty else { return [] }
        var output = "", position = wiFormat.startIndex, remaining = StoryBuffer.maxBytes
        let size = text.utf8.count
        while let token = wiFormat.range(of: "{0}", options: .literal, range: position..<wiFormat.endIndex) {
            let prefix = wiFormat[position..<token.lowerBound]
            guard prefix.utf8.count <= remaining, size <= remaining - prefix.utf8.count else { return rows }
            remaining -= prefix.utf8.count + size
            output += prefix
            output += text
            position = token.upperBound
        }
        let tail = wiFormat[position...]
        guard tail.utf8.count <= remaining else { return rows }
        output += tail
        return [first.withContent(output)]
    }

    /// The old editor stored the whole format after a single edit. Keep that edit while
    /// importing keys the old schema did not understand.
    mutating func fillMissingTemplates(from source: Self?) {
        sendIfEmpty = sendIfEmpty ?? source?.sendIfEmpty
        newGroupChatPrompt = newGroupChatPrompt ?? source?.newGroupChatPrompt
        newExampleChatPrompt = newExampleChatPrompt ?? source?.newExampleChatPrompt
        groupNudgePrompt = groupNudgePrompt ?? source?.groupNudgePrompt
        impersonationPrompt = impersonationPrompt ?? source?.impersonationPrompt
        assistantImpersonation = assistantImpersonation ?? source?.assistantImpersonation
        scenarioFormat = scenarioFormat ?? source?.scenarioFormat
        personalityFormat = personalityFormat ?? source?.personalityFormat
        wiFormat = wiFormat ?? source?.wiFormat
        continuePrefill = continuePrefill ?? source?.continuePrefill
        continuePostfix = continuePostfix ?? source?.continuePostfix
    }
}

extension StoryPresetSlot {
    static func tavernMessages(for entry: StoryPresetEntry, session: StorySession,
                               format: StoryPresetChatFormat? = nil,
                               expand: (String) -> String) -> [StoryModelMessage] {
        let card = session.speakerCard
        let template: String
        func formatted(_ body: String?, _ wrapper: String?) -> String {
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
            guard let wrapper, !wrapper.isEmpty else { return body }
            return wrapper
        }
        switch entry.slot {
        case .charDescription: template = card?.description ?? ""
        case .charPersonality: template = formatted(card?.personality, format?.personalityFormat)
        case .personaDescription: template = session.personaText
        case .scenario: template = formatted(card?.scenario, format?.scenarioFormat)
        case .dialogueExamples:
            let body = expand(card?.mesExample ?? "")
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            let divider = format?.newExampleChatPrompt.map(expand) ?? ""
            return examples(body, user: session.playerName, character: session.characterName,
                            fallbackRole: entry.role, divider: divider)
        default: return []
        }
        let content = expand(template)
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        return [.init(role: entry.role, content: content)]
    }

    /// Speaker names are parsed after macro expansion. Continuation lines stay with their
    /// speaker, and a block with no labels remains a literal example in the marker's role.
    static func examples(_ text: String, user: String, character: String, fallbackRole: String,
                         divider: String = "") -> [StoryModelMessage] {
        var messages = [StoryModelMessage](), role = fallbackRole, body = [String]()
        var startsExample = true
        func flush() {
            let value = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                if startsExample, !divider.isEmpty { messages.append(.init(role: "system", content: divider)) }
                messages.append(.init(role: role, content: value))
                startsExample = false
            }
            body.removeAll(keepingCapacity: true)
        }
        let speakers = [(user, "user"), (character, "assistant"), ("<USER>", "user"), ("<BOT>", "assistant")]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.uppercased() == "<START>" {
                flush()
                startsExample = true
                role = fallbackRole
            } else if let colon = trimmed.firstIndex(where: { $0 == ":" || $0 == "：" }),
                      let match = speakers.first(where: { !$0.0.isEmpty && trimmed[..<colon] == $0.0 }) {
                flush()
                role = match.1
                body.append(String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
            } else {
                body.append(line)
            }
        }
        flush()
        return messages
    }
}
