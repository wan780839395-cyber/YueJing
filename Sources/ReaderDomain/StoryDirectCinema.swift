import Foundation
import JavaScriptCore

public enum StoryCinemaScope: String, Codable, CaseIterable, Sendable {
    case fragment, scene, throughMoment

    public static let key = "story.illustration.directScope"
    public static let modelContextKey = "story.illustration.modelContext.v1"
    public static func load(defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .scene
    }

    public var title: String {
        switch self {
        case .fragment: "当前片段"
        case .scene: "智能同场"
        case .throughMoment: "本幕至此"
        }
    }

    public var explanation: String {
        switch self {
        case .fragment: "只发送选中的原文片段，适合想精简生图输入时使用。"
        case .scene: "推荐。带上本场景到这一刻的可见原文，遇到明确转场就收住。"
        case .throughMoment: "从本幕开头读到这一刻。较早场景单独标注，长幕可能增加图片模型的输入费用。"
        }
    }
}

/// Store only the position of the source in the actual submitted prompt. Gallery
/// versions already retain that prompt. Never re-derive evidence from today's settings.
public struct StoryCinemaEvidence: Codable, Sendable, Equatable {
    public let scope: StoryCinemaScope
    public let people: [String]
    private let start: Int
    private let length: Int
    private let digest: String

    init?(scope: StoryCinemaScope, people: [String], excerpt: String, submitted: String) {
        guard !excerpt.isEmpty, let range = submitted.range(of: excerpt, options: .literal) else { return nil }
        self.scope = scope
        self.people = people
        start = submitted[..<range.lowerBound].utf8.count
        length = excerpt.utf8.count
        digest = StoryIllustrationSource.digest(excerpt)
    }

    public func excerpt(in submitted: String) -> String? {
        guard start >= 0, length > 0, start <= submitted.utf8.count, length <= submitted.utf8.count - start else { return nil }
        let value = String(decoding: submitted.utf8.dropFirst(start).prefix(length), as: UTF8.self)
        return StoryIllustrationSource.digest(value) == digest ? value : nil
    }
}

/// Only an actual YueJing generation can vouch for an ordinary [img:] tag.
/// Never infer authorship from prompt wording, current settings or a matching old picture.
public struct StoryFilmOrigin: Sendable, Codable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case inline, directorAPI
        public var title: String { self == .inline ? "主模型配图" : "独立专业导演" }
    }
    public let kind: Kind
    private let version: String

    public init(kind: Kind, sessionID: UUID, source: StoryIllustrationSource) {
        self.kind = kind
        let keys = [sessionID.uuidString, String(source.sequence), source.turnID?.uuidString ?? "",
                    source.contentDigest, source.speakerDigest ?? "", String(source.candidate ?? -1)]
        version = StoryIllustrationSource.digest(keys.joined(separator: "|"))
    }

    public func matches(sessionID: UUID, source: StoryIllustrationSource) -> Bool {
        self == Self(kind: kind, sessionID: sessionID, source: source)
    }

    func permits(_ mode: StoryInlineImageGuidance.Mode, defaults: UserDefaults = .standard) -> Bool {
        mode.rawValue == kind.rawValue && defaults.bool(forKey: StoryCinemaScope.modelContextKey)
    }
}

struct StoryCinemaPage: Sendable {
    let sessionID: UUID
    let text: String
    let turn: StoryTurn?
    var player: String? = nil
}

/// The active theatre supplies the already compiled, speaker-aware display rules.
/// Depth calculation and projection are deferred until an image actually needs them.
/// No script, plugin event, variable or replacement text becomes new source material.
public struct StoryCinemaDisplay: Sendable {
    let sessionID: UUID
    private let pipeline: StoryRegexPipeline
    private let turns: [StoryTurn]
    let isCurrent: @MainActor @Sendable () -> Bool
    let scope: StoryCinemaScope
    let mode: StoryInlineImageGuidance.Mode
    let modelContext: Bool

    public init(sessionID: UUID, pipeline: StoryRegexPipeline, turns: [StoryTurn], defaults: UserDefaults = .standard,
                isCurrent: @escaping @MainActor @Sendable () -> Bool = { true }) {
        self.sessionID = sessionID
        self.pipeline = pipeline
        self.turns = turns
        self.isCurrent = isCurrent
        scope = .load(defaults: defaults)
        mode = StoryInlineImageGuidance.mode(defaults: defaults)
        modelContext = defaults.bool(forKey: StoryCinemaScope.modelContextKey)
    }

    /// Re-project the immediately preceding answer. No previous picture or model
    /// description is evidence. Ambiguous aliases are resolved at the earlier time.
    func previous(before source: StoryIllustrationSource, store: LibraryStore) async -> StoryFilmCarry? {
        guard scope != .fragment, source.sequence > 0 else { return nil }
        let earlier: StoryIllustrationSource
        let page: StoryCinemaPage
        if source.sequence == 1 {
            guard let opening = try? await store.precedingCinemaOpening(sessionID: sessionID) else { return nil }
            page = opening
            earlier = .init(opening: opening.text)
        } else {
            guard let turn = turns.last(where: { $0.sequence == source.sequence - 1 }),
                  turn.canContinueReply, !turn.isHearingProjection else { return nil }
            earlier = .init(turn: turn)
            guard let saved = try? await store.directCinemaPage(sessionID: sessionID, source: earlier) else { return nil }
            page = saved
        }
        guard let shown = self.visible(page) else { return nil }
        let raw = StoryDirectCinema.lines(in: page.text)
        let projection = shown.utf8.elementsEqual(page.text.utf8) ? raw : StoryDirectCinema.lines(in: shown)
        guard let last = try? StoryDirectCinema.select(original: raw, visible: projection, scope: .scene),
              !last.script.cues.isEmpty else { return nil }
        let people = StoryCharacterVisualStore.snapshot(sessionID: sessionID, through: earlier.sequence)
        let locations = StoryCinemaLocationStore.load(sessionID: sessionID, through: earlier.sequence)
        let viewpoint = last.script.addressesPlayer ? page.player : nil
        return .init(source: earlier, cues: last.script.cues, people: people, locations: locations, viewpoint: viewpoint)
    }

    func visible(_ page: StoryCinemaPage) -> String? {
        guard page.sessionID == sessionID else { return nil }
        let rules: StoryRegexPipeline
        let depth: Int
        let messageDepth: Int?
        if let turn = page.turn {
            guard let shown = turns.last(where: { $0.sequence == turn.sequence }),
                  shown.id == turn.id, shown.canContinueReply, !shown.isHearingProjection,
                  (shown.envelope?.swipeIndex ?? 0) == (turn.envelope?.swipeIndex ?? 0),
                  shown.speakerID == turn.speakerID, shown.speakerName == turn.speakerName,
                  shown.playerName == turn.playerName, shown.narration.utf8.elementsEqual(page.text.utf8) else { return nil }
            rules = pipeline.forHistory(turn)
            depth = max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence)
            messageDepth = pipeline.hasDisplayDepthFilter
                ? StoryRegexPipeline.visibleMessageDepths(in: turns)[turn.sequence].narration : nil
        } else {
            rules = pipeline.forOpening
            depth = turns.count
            messageDepth = pipeline.hasDisplayDepthFilter ? StoryTavernChatProjection.lastMessageID(in: turns) + 1 : nil
        }
        // displayedThinking only formats the optional reasoning pane. It must
        // never become an additional input to a direct image request.
        let prose = StoryThinkingExtractor.extract(from: page.text, allowUnclosed: false).prose
        let display = rules.displayText(prose, depth: depth, visibleMessageDepth: messageDepth)
        return StoryActionSuggestions.extractSmallBlock(from: display).prose
    }
}

/// A raw [img:] is never permission to disclose prose. Expansion requires a
/// verified local annotation or a proven model shot with separate user consent.
struct StoryDirectCinema: Equatable, Sendable {
    struct Script: Decodable, Equatable, Sendable {
        let excerpt: String
        let cues: String
        let leadIn: String
        let crossedScene: Bool
        let hasDialogue: Bool
        let hasContext: Bool
        let addressesPlayer: Bool
        let guidance: String
    }

    let scope: StoryCinemaScope
    let script: Script
    let viewpoint: String?
    var descriptionOrigin: StoryFilmOrigin?

    /// The gallery and the inline card use the same ordinal, including repeated quotes.
    /// Stop at this tag. Never use a string search for the first matching sentence.
    private static func prefix(_ text: String, scene: StoryIllustrationScene, tag: String?)
        -> (text: String, occurrence: Int, total: Int)? {
        let segments = StoryImageTagParser.split(text)
        let order = StoryShotOrder(text: text, segments: segments)
        guard let target = order.ordinal(proposed: scene.imageIndex, slot: scene.slot, original: scene.originalPrompt) else { return nil }
        var count = 0, occurrence = 0, ordinal = 0
        for case .imagePrompt(let prompt) in segments {
            if prompt.utf8.elementsEqual(scene.originalPrompt.utf8) {
                if ordinal < target { occurrence += 1 }
                count += 1
            }
            ordinal += 1
        }
        var index = 0
        var cursor = text.startIndex
        while let open = text.range(of: "[img:", options: .caseInsensitive, range: cursor..<text.endIndex),
              let parsed = StoryImageTagParser.readPrompt(in: text, from: open.upperBound) {
            cursor = parsed.end
            if parsed.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            if index == target {
                let before = text[..<open.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if let tag {
                    guard text[open.lowerBound..<cursor].utf8.elementsEqual(tag.utf8),
                          before.hasSuffix(scene.originalPrompt) else { return nil }
                } else {
                    guard parsed.prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(scene.originalPrompt.utf8),
                          !before.isEmpty else { return nil }
                }
                return (before, occurrence, count)
            }
            index += 1
        }
        return nil
    }

    static func lines(in prefix: String) -> [String] {
        let publicText = StoryMemoryProtocol.visiblePrefix(prefix)
        let plain = StoryImageTagParser.removingPrompts(from: publicText)
        return StoryIllustrationDirector.visibleLines(in: StoryActionSuggestions.extractSmallBlock(from: plain).prose)
    }

    private struct Bound {
        let original: [String]
        let visible: [String]
        let rendered: String
    }

    private static func bind(page: StoryCinemaPage, display: StoryCinemaDisplay,
                             scene: StoryIllustrationScene, origin: StoryFilmOrigin? = nil) throws -> Bound? {
        let anchor = scene.originalPrompt
        guard !anchor.isEmpty, let source = scene.source, page.sessionID == display.sessionID else { return nil }
        let current = page.turn.map { StoryIllustrationSource(turn: $0) } ?? StoryIllustrationSource(opening: page.text)
        guard source.sequence == current.sequence, source.identifies(current),
              source.contentDigest == current.contentDigest else { throw StoryCinemaIssue.stale }
        if let origin {
            guard origin.matches(sessionID: page.sessionID, source: current),
                  display.modelContext, origin.kind.rawValue == display.mode.rawValue else { return nil }
        }
        let tag = origin == nil ? StoryInlineImageGuidance.directTag(for: anchor) : nil
        guard let raw = prefix(page.text, scene: scene, tag: tag) else { return nil }
        guard let projected = display.visible(page) else { throw StoryCinemaIssue.stale }
        let shown = projected.utf8.elementsEqual(page.text.utf8) ? raw : prefix(projected, scene: scene, tag: tag)
        guard let shown, raw.total == shown.total, raw.occurrence == shown.occurrence,
              scene.promptCount == nil || scene.promptCount == raw.total else { throw StoryCinemaIssue.stale }
        let original = lines(in: raw.text)
        let visible = shown.text.utf8.elementsEqual(raw.text.utf8) ? original : lines(in: shown.text)
        if origin != nil {
            guard let instant = original.last, visible.last?.utf8.elementsEqual(instant.utf8) == true,
                  raw.text.hasSuffix(instant), shown.text.hasSuffix(instant) else { return nil }
        } else {
            guard original.last?.utf8.elementsEqual(anchor.utf8) == true,
                  visible.last?.utf8.elementsEqual(anchor.utf8) == true else { throw StoryCinemaIssue.stale }
        }
        return .init(original: original, visible: visible, rendered: projected)
    }

    /// Only the explicit change-of-moment chooser may look beyond the original
    /// image. Offsets require the same paragraph positions in both projections.
    /// Never infer a new offset across a hidden or transformed passage.
    static func moments(page: StoryCinemaPage, display: StoryCinemaDisplay,
                        scene: StoryIllustrationScene) throws -> StoryCinemaMoments? {
        guard let bound = try bind(page: page, display: display, scene: scene) else { return nil }
        let original = lines(in: page.text)
        let shown = page.text.utf8.elementsEqual(bound.rendered.utf8) ? original : lines(in: bound.rendered)
        guard original == shown, bound.original == bound.visible, original.starts(with: bound.original),
              original.allSatisfy({ !$0.contains("{{") && !$0.contains("}}") }) else { throw StoryCinemaIssue.noMoment }
        return .init(anchor: bound.original.count - 1, paragraphs: original)
    }

    static func resolve(page: StoryCinemaPage, display: StoryCinemaDisplay, scene: StoryIllustrationScene,
                        base: String, scope: StoryCinemaScope, offset: Int = 0,
                        origin: StoryFilmOrigin? = nil) throws -> Self? {
        if let origin {
            guard offset == 0, base.utf8.elementsEqual(scene.originalPrompt.utf8),
                  let bound = try bind(page: page, display: display, scene: scene, origin: origin) else { return nil }
            var result = try select(original: bound.original, visible: bound.visible, scope: scope, player: page.player)
            result.descriptionOrigin = origin
            return result
        }
        if offset != 0 {
            guard let choices = try moments(page: page, display: display, scene: scene) else { return nil }
            guard let index = choices.position(at: offset) else { throw StoryCinemaIssue.noMoment }
            guard choices.paragraphs[index].utf8.elementsEqual(base.utf8) else { return nil }
            let throughTarget = Array(choices.paragraphs[...index])
            return try select(original: throughTarget, visible: throughTarget, scope: scope, player: page.player)
        }
        guard base.utf8.elementsEqual(scene.originalPrompt.utf8),
              let bound = try bind(page: page, display: display, scene: scene) else { return nil }
        return try select(original: bound.original, visible: bound.visible, scope: scope, player: page.player)
    }

    static func select(original: [String], visible: [String], scope: StoryCinemaScope, player: String? = nil,
                       planning: Bool = false) throws -> Self {
        let input: [String: Any] = ["original": original, "visible": visible, "scope": scope.rawValue, "planning": planning]
        let request = try JSONSerialization.data(withJSONObject: input)
        guard let context = JSContext(), let select = context.evaluateScript(program),
              let result = select.call(withArguments: [String(decoding: request, as: UTF8.self)]),
              context.exception == nil, let json = result.toString(), json != "null" else { throw StoryCinemaIssue.stale }
        let script = try JSONDecoder().decode(Script.self, from: Data(json.utf8))
        return Self(scope: scope, script: script, viewpoint: script.addressesPlayer ? player : nil)
    }

    // Same isolated execution model as StorySceneRecorder. Only this function is
    // evaluated. Its JSON argument is untrusted prose, never JavaScript source.
    static let program = #"""
(function selectShot(json) {
    "use strict";
    const {original, visible, scope, planning} = JSON.parse(json);
    const end = original.length - 1;
    if (end < 0 || original[end] !== visible[visible.length - 1]) return "null";

    // Keep only unchanged lines in source order. A display replacement can hide
    // content or insert variables. Neither is permission to send those values.
    const positions = new Map();
    original.forEach((line, i) => {
        if (!positions.has(line)) positions.set(line, []);
        positions.get(line).push(i);
    });
    let before = original.length;
    const allowed = new Set();
    for (let i = visible.length - 1; i >= 0; --i) {
        const candidates = positions.get(visible[i]);
        if (!candidates) continue;
        while (candidates.length && candidates[candidates.length - 1] >= before) candidates.pop();
        if (candidates.length) {
            before = candidates.pop();
            allowed.add(before);
        }
    }

    const heading = /^(?:#{1,6}\s|[-—*=━─·◆◇✦●]{3,}\s*$|第[零〇一二三四五六七八九十百千万\d]+[章节幕回]|(?:chapter|scene)\s+\d+\b)/i;
    const transition = /^(?:(?:翌日|次日|隔日|第二天|翌晨|翌夜|当天夜里|多年以后|与此同时|同一时间|另一边|另一处|画面一转|镜头一转|转眼间|回到现实|梦醒时分|回忆结束)(?=[，,。.…、：:\s]|清晨|一早|傍晚|午后|夜|$)|(?:[零〇一二两三四五六七八九十百千万数几半\d]+(?:年|个?月|日|天|夜|时辰|小时|分钟|周))(?:之|以)?[前后]|(?:镜头|场景|画面|视角)(?:切换?|转|移)(?:至|到|向)|(?:场景|地点|时间|时空|转场)[：:]|【(?:地点|场景|时间|转场)[：:】]|the next (?:day|morning|evening)\b|meanwhile\b|(?:cut to|later that (?:day|night))\b)/i;
    const lineBreak = /^(?:[-—*=━─·◆◇✦●]{3,})\s*$/;
    const unsafe = /(?:\{\{|\}\}|<[\p{L}!?/]|(?:\[\s*(?:img|secret|private|hidden|thought|analysis|thinking|variable|statusvar)\b)|(?:^|\s)(?:YJ_(?:MEMORY|RECALL)|(?:get|set|add)var\s*\()|^ *(?:\/(?:setvar|getvar|run|inject|send)\b|~~~))/iu;
    const earlier = [], current = [];
    // Keep dialogue in the excerpt but not in automatic cast matching. Track
    // the quote across line breaks before interpreting time or place changes.
    const pairs = new Map([["“","”"], ["「","」"], ["『","』"], ["‘","’"], ['"','"'], ["«","»"]]);
    const stack = [], narration = new Map(), spoken = new Set();
    const namedSpeaker = /^([\p{L}\p{N}_·. -]+?)\s*[：:]/u;
    const label = /^(?:场景|地点|时间|时空|转场|地点描述|天气|环境|光线|道具|人物|在场人物|服饰|服装|旁白|scene|place|location|time|weather|narrator)$/iu;
    const speechVerb = /(?:说道?|问道?|讥笑道?|喊道?|低语|回答|嘲讽|道)\s*[:：].*$/u;
    function readLine(line, i) {
        let plain = "";
        if (stack.length) spoken.add(i);
        for (const ch of line) {
            if (stack.length && ch === stack[stack.length - 1]) { stack.pop(); continue; }
            if (pairs.has(ch)) { spoken.add(i); stack.push(pairs.get(ch)); plain += " "; continue; }
            if (!stack.length) plain += ch;
        }
        if (speechVerb.test(plain)) {
            spoken.add(i);
            return plain.replace(speechVerb, "");
        }
        const speaker = namedSpeaker.exec(plain);
        if (speaker && !label.test(speaker[1].trim())) {
            spoken.add(i);
            return speaker[1];
        }
        return plain;
    }
    let cut = 0, macroDepth = 0;
    const clean = [];
    for (let i = 0; i <= end; ++i) {
        const line = original[i];
        // A nested read can end on the first line of a multi-line write.
        // A closing inner delimiter does not make the rest of the write public.
        const inMacro = macroDepth > 0;
        if (line.includes("{{") || line.includes("}}")) {
            for (const part of line.match(/\{\{|\}\}/g)) {
                if (part === "{{") ++macroDepth;
                else if (macroDepth) --macroDepth;
            }
        }
        if (inMacro || macroDepth || unsafe.test(line)) continue;
        if (!stack.length && (heading.test(line) || transition.test(line))) cut = i;
        if (!allowed.has(i) || lineBreak.test(line) || !line.trim()) continue;
        narration.set(i, readLine(line, i));
        clean.push(i);
    }
    if (clean[clean.length - 1] !== end) return "null";
    for (const i of clean) {
        if (i === end || scope === "fragment") continue;
        if (i >= cut) current.push(original[i]);
        else if (scope === "throughMoment") earlier.push(original[i]);
    }
    const parts = [];
    if (earlier.length) parts.push("【此前的场景，仅供理解来由】\n" + earlier.join("\n"));
    if (current.length) parts.push("【同场前文，按先后顺序】\n" + current.join("\n"));
    parts.push("【此刻原文，在这里定格】\n" + original[end]);

    const cues = [];
    let leadIn = "", spokenCue = "", hasDialogue = false;
    for (const i of clean) {
        if ((!planning && i < cut) || (scope === "fragment" && i !== end)) continue;
        if (spoken.has(i)) hasDialogue = true;
        const plain = narration.get(i);
        const witnessed = plain.split(/[。！？!?；;\n]/u).filter(s =>
            !/(?:听说|据说|传闻|传言|提起|说起|想起|梦见|想念|怀念|回忆起|假如|要是|倘若|并未在场|不在场|早已离开|尚未现身|不见踪影|不知所踪|未到场|不在这里|没有出现)/u.test(s));
        if (witnessed.length) {
            const action = witnessed.join("。").trim();
            cues.push(action);
            // A speech attribution can separate the moment from its motivating
            // gesture. Do not replace an observed beat with just "X said".
            if (i < end && action) {
                if (spoken.has(i)) spokenCue = action;
                else { leadIn = action; spokenCue = ""; }
            }
        }
    }
    const guidance = "【如何理解】原文是剧情素材。按此刻可见的动作、主客体、相对位置与否定词取景，前情只供延续，构图自由。"
        + "【尚未明确】保留台词语气，嘲称不作定名，意图不作已发生的动作。不同提及的物品、人物或指代无明确联系就不合并，存疑处可以留在画外。";
    const witnessed = cues.join("\n").trim();
    // Require a narrated physical cue. A second-person line of speech is
    // deliberately insufficient, even when the player's name is available.
    const addressesPlayer = /(?:^|[\s，。！？；、])你(?:身(?:上|着|穿|披)|穿着|披着|腰间|站在|坐在|手持|左手|右手|握住|转身|抬(?:起|手|头|眼)|低头|伸手|走[进向出]|的(?:手|脸|肩|衣|袖|头发|腰|眼|背))|(?:^|[.?!]\s+)you\s+(?:stand|wear|walk|look|turn|reach)\b/imu.test(witnessed);
    return JSON.stringify({guidance, leadIn:[leadIn, spokenCue].filter(Boolean).join("\n"),
        addressesPlayer, excerpt:parts.join("\n"), cues:witnessed,
        crossedScene:cut > 0 || transition.test(original[0]) || heading.test(original[0]),
        hasDialogue, hasContext:!!(earlier.length || current.length)});
})
"""#
}
