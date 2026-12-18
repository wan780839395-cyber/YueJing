import Foundation

public struct StoryWorldEvent: Identifiable, Codable, Equatable, Sendable {
    public enum Knowledge: String, Codable, Sendable {
        case observed, report, rumor, hidden, belief
        public var title: String {
            switch self {
            case .observed: "亲历"
            case .report: "见闻"
            case .rumor: "传闻"
            case .hidden: "幕后"
            case .belief: "人物认知"
            }
        }
    }
    public let id: UUID
    public let turn, minute: Int
    public let channel, text: String
    public let knowledge: Knowledge
    public let witnesses: [String]
    public var known: Bool { knowledge != .hidden && knowledge != .belief }

    init(turn: Int, minute: Int, channel: String, text: String, knowledge: Knowledge, witnesses: [String] = []) {
        self.id = UUID()
        self.turn = turn
        self.minute = minute
        self.channel = channel
        self.text = text
        self.knowledge = knowledge
        self.witnesses = witnesses
    }
}

/// A date can become due locally. It never settles an uncertain outcome or forces an action on the player.
public struct StoryWorldPlan: Codable, Equatable, Identifiable, Sendable {
    public static let rumorChannel = "传闻"
    public let id: UUID
    public let title: String
    public let dueMinute: Int
    public let subjects: [String]
    public let certain: Bool
    public let channel: String
    public let known: Bool
    public let createdTurn: Int
    var lastConsideredTurn: Int?
    var subjectID: UUID?
    public var isRumor: Bool { channel == Self.rumorChannel }

    public init(title: String, dueMinute: Int, subjects: [String] = [], certain: Bool,
                channel: String = "约定", known: Bool = true, createdTurn: Int) {
        id = UUID()
        self.title = title
        self.dueMinute = dueMinute
        self.subjects = subjects
        self.certain = certain
        self.channel = channel
        self.known = known
        self.createdTurn = createdTurn
    }

    /// A date or the player's confirmation establishes when a rumor circulates.
    /// Its underlying claim still needs independent evidence.
    func arrival(turn: Int, confirmedAt minute: Int? = nil) -> StoryWorldEvent {
        let knowledge: StoryWorldEvent.Knowledge
        if !known { knowledge = .hidden }
        else if isRumor { knowledge = .rumor }
        else { knowledge = minute == nil ? .report : .observed }
        return .init(turn: turn, minute: minute ?? dueMinute, channel: channel, text: title,
                     knowledge: knowledge, witnesses: subjects)
    }

    func participants(_ names: StoryPeople.Names) -> Set<UUID> {
        // Named subjects of an unconfirmed claim are not actors committed to carrying it out.
        guard !isRumor else { return [] }
        if let subjectID { return [subjectID] }
        return Set(subjects.compactMap { names.owners[StoryPeople.key($0)] })
    }
}

/// An explicitly public excerpt can arrive later. A dispatch never carries the original offstage
/// outcome, witnesses' beliefs, or the sender's personal record into the player's timeline.
struct StoryWorldDispatch: Codable, Equatable, Sendable {
    enum Route: String, Codable, Sendable { case reunion, letter, bulletin }
    let route: Route
    let author: UUID
    let earliest: Int
    let location: String
    let text: String
    let rumor: Bool

    func deliver(stage: StorySceneRecorder.Result, cast: [StoryCharacterVisualSheet], minute: Int,
                 turn: Int) -> StoryWorldEvent? {
        guard minute >= earliest, let i = StoryPeople.uniqueIndex(id: author, name: "", in: cast) else { return nil }
        let name = cast[i].name
        let channel: String
        switch route {
        case .reunion:
            guard cast[i].dossier.life != .deceased, let present = stage.present,
                  present.contains(where: { StoryPeople.uniqueIndex(name: $0, in: cast) == i }) else { return nil }
            channel = "故人重逢 · " + name
        case .letter:
            channel = "来信 · " + name
        case .bulletin:
            guard !location.isEmpty, StoryPeople.key(stage.location) == StoryPeople.key(location) else { return nil }
            channel = location + " · 公告"
        }
        return .init(turn: turn, minute: minute, channel: channel, text: text, knowledge: rumor ? .rumor : .report)
    }
}

struct StoryWorldCursor: Codable, Equatable, Sendable, Hashable {
    let turn: Int
    let id: UUID
    init(turn: Int) { self.turn = turn; id = UUID() }
    var key: String { "\(turn)-\(id.uuidString)" }
}

struct StoryWorldState: Codable, Sendable, Equatable {
    var minute = 0
    var time = "", weather = "", location = ""
    var present: [String]?
    var props: [String] = []
    var plans: [StoryWorldPlan] = []
    var lastAdvance: Int?
    var lastInferredMinute: Int?
    var lastInferredTurn: Int?
    var background: [UUID: StoryWorldActor] = [:]
    var dispatches: [StoryWorldDispatch]?

    mutating func deliver(_ stage: StorySceneRecorder.Result, cast: [StoryCharacterVisualSheet], turn: Int) -> [StoryWorldEvent] {
        guard let dispatches, !dispatches.isEmpty else { return [] }
        var reports = [StoryWorldEvent]()
        var waiting = [StoryWorldDispatch]()
        for mail in dispatches {
            if let event = mail.deliver(stage: stage, cast: cast, minute: minute, turn: turn) { reports.append(event) }
            else { waiting.append(mail) }
        }
        self.dispatches = waiting.isEmpty ? nil : waiting
        return reports
    }

    mutating func schedule(_ plan: StoryWorldPlan) {
        guard !plan.title.isEmpty, !plans.contains(where: {
            $0.title == plan.title && $0.subjectID == plan.subjectID && $0.subjects == plan.subjects && $0.known == plan.known
                && $0.isRumor == plan.isRumor
                && ($0.dueMinute == plan.dueMinute || $0.channel == "场记")
        }) else { return }
        plans.append(plan)
    }

    mutating func advance(_ stage: StorySceneRecorder.Result, turn: Int) -> [StoryWorldEvent] {
        let next = minute.addingReportingOverflow(stage.elapsed)
        if stage.elapsed > 0, !next.overflow {
            minute = next.partialValue
            lastAdvance = turn
            if stage.time.isEmpty { time = "" }
            if stage.weather.isEmpty { weather = "" }
        }
        if !stage.time.isEmpty { time = stage.time }
        if !stage.location.isEmpty { location = stage.location }
        if !stage.weather.isEmpty { weather = stage.weather }
        if let names = stage.present { present = names }
        if let items = stage.items { props = items }
        for entry in stage.appointments {
            let due = minute.addingReportingOverflow(entry.afterMinutes)
            if !due.overflow {
                schedule(.init(title: entry.title, dueMinute: due.partialValue, subjects: entry.subjects,
                               certain: entry.certain, channel: entry.source, createdTurn: turn))
            }
        }
        var news = [StoryWorldEvent]()
        if !stage.summary.isEmpty {
            news.append(.init(turn: turn, minute: minute, channel: "本幕", text: stage.summary, knowledge: .observed))
        }
        for report in stage.reports {
            news.append(.init(turn: turn, minute: minute, channel: report.channel, text: report.text,
                              knowledge: report.rumor ? .rumor : .report, witnesses: report.witnesses))
        }
        for plan in plans where plan.certain && plan.dueMinute <= minute {
            news.append(plan.arrival(turn: turn))
        }
        plans.removeAll { $0.certain && $0.dueMinute <= minute }
        return news
    }

    func elapsedLabel(settings: StoryWorldSettings) -> String {
        Self.interval(minute, settings: settings)
    }

    static func interval(_ minutes: Int, settings: StoryWorldSettings) -> String {
        let total = max(0, minutes)
        let hours = total / 60, days = hours / max(1, settings.hoursPerDay)
        let years = days / max(1, settings.daysPerYear)
        let components: [(Int, String)] = [(years,"年"), (days % max(1, settings.daysPerYear),"天"),
                                            (hours % max(1, settings.hoursPerDay),"小时"), (total % 60,"分钟")]
        let value = components.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined()
        return value.isEmpty ? "尚无明确时间跨度" : value
    }
}

/// Offstage data is deliberately separate from all player-visible people and prompt projections.
struct StoryWorldActor: Codable, Equatable, Sendable {
    var place, goal, resources, obstacle, nextAction: String
    var lastMinute: Int
    var ties: [UUID: [String: String]]
    var lastOutcome: String?
    var belief: String?
    var witnessed: [UUID: String]?
}

/// Each cursor identifies an immutable revision, including an alternate at the same turn.
/// Maintain binary checkpoints of the *recorded frames* so gaps in the script, branch edits
/// and deleted turns never redirect a historical shot to a sibling of its own timeline.
private struct StoryWorldTrail: Codable, Equatable, Sendable {
    let count: Int
    let links: [StoryWorldCursor]

    init(appending cursor: StoryWorldCursor, to parent: StoryWorldTrail?) {
        let next = (parent?.count ?? 0).addingReportingOverflow(1)
        count = next.overflow || next.partialValue < 1 ? 1 : next.partialValue
        var chain = [cursor]
        if let parent, count > 1 {
            chain.append(contentsOf: parent.links.dropFirst(count.trailingZeroBitCount))
        }
        links = chain
    }

    func prior(from cursor: StoryWorldCursor, through cutoff: Int, fallback: StoryWorldCursor?) -> StoryWorldCursor? {
        guard links.first == fallback else { return fallback }
        return links.last { $0.turn >= cutoff && $0.turn < cursor.turn } ?? fallback
    }
}

struct StoryWorldFrame: Codable, Equatable, Sendable {
    var cursor: StoryWorldCursor
    private(set) var previous: StoryWorldCursor?
    private var trail: StoryWorldTrail?

    func prior(through cutoff: Int) -> StoryWorldCursor? {
        trail?.prior(from: cursor, through: cutoff, fallback: previous) ?? previous
    }

    var source: StoryIllustrationSource?
    /// Saved at the moment of narration, before another persona can take the same name.
    var playerID: UUID?
    var state: StoryWorldState
    var priorTime = "", priorLocation = "", priorWeather = ""
    var priorProps: [String] = []
    var stage: StorySceneRecorder.Result
    var looks: [StoryShotLook] = []
    var news: [StoryWorldEvent] = []
    var assists: [StoryTaskKind] = []

    init(turn: Int, prior: StoryWorldFrame?, stage: StorySceneRecorder.Result, source: StoryIllustrationSource?,
         settings: StoryWorldSettings) {
        cursor = StoryWorldCursor(turn: turn)
        if let prior, prior.cursor.turn == turn {
            // Materializing a recovered placeholder replaces its column in the same branch.
            previous = prior.previous
            trail = prior.trail
        } else if let prior {
            previous = prior.cursor
            trail = StoryWorldTrail(appending: prior.cursor, to: prior.trail)
        }
        state = prior?.state ?? .init()
        priorTime = state.time
        priorLocation = state.location
        priorWeather = state.weather
        priorProps = state.props
        self.stage = stage
        self.source = source
        if settings.world { news = state.advance(stage, turn: turn) }
    }
}

public struct StoryWorldSnapshot: Sendable {
    public let turn, minute: Int
    public let time, weather, location, elapsed: String
    public let present, items, summarySources, variableFields: [String]
    public let plans: [StoryWorldPlan]
    public let reports: [StoryWorldEvent]
    public let assists: [StoryTaskKind]
    public let recorded: Bool

    init(_ frame: StoryWorldFrame?, settings: StoryWorldSettings, reports: [StoryWorldEvent]) {
        let state = frame?.state ?? .init()
        turn = frame?.cursor.turn ?? 0
        minute = state.minute
        time = state.time
        weather = state.weather
        location = state.location
        elapsed = state.elapsedLabel(settings: settings)
        present = state.present ?? []
        items = state.props
        summarySources = frame?.stage.tags ?? []
        variableFields = frame?.stage.managed ?? []
        plans = state.plans.filter(\.known).sorted { $0.dueMinute < $1.dueMinute }
        self.reports = reports.filter(\.known)
        assists = frame?.assists ?? []
        recorded = frame?.source != nil
    }
}

/// One immutable node per published scene. Swipe frames store just a cursor. A fork copies only its
/// prefix, including alternate choices through that point. Deleted sessions cannot revive via a late job.
enum StoryWorldJournal {
    struct Annotation: Codable, Sendable {
        let sessionID: UUID
        let turnID: UUID
        let previousRevision: Int
    }

    struct ImageIndex: Codable, Sendable {
        let positions: [Int]
        let order: StoryShotOrder?
        var annotation: Annotation?
    }
    static let changed = Notification.Name("YueJing.StoryWorld.changed")
    private static let lock = NSLock()
    private static let prefix = "story.world.head.v1."
    private static func directory(_ id: UUID, root: URL?) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YueJing/StoryWorld", isDirectory: true)
        return base.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func head(_ id: UUID, defaults: UserDefaults = .standard) -> StoryWorldCursor? {
        guard let bytes = defaults.data(forKey: prefix + id.uuidString) else { return nil }
        return try? JSONDecoder().decode(StoryWorldCursor.self, from: bytes)
    }

    static func publish(_ cursor: StoryWorldCursor?, sessionID id: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            if let cursor, let bytes = try? JSONEncoder().encode(cursor) { defaults.set(bytes, forKey: prefix + id.uuidString) }
            else { defaults.removeObject(forKey: prefix + id.uuidString) }
        }
        if defaults === UserDefaults.standard { NotificationCenter.default.post(name: changed, object: id) }
    }

    static func read(_ cursor: StoryWorldCursor?, sessionID id: UUID, root: URL? = nil) -> StoryWorldFrame? {
        guard let cursor else { return nil }
        let file = directory(id, root: root).appendingPathComponent(cursor.key + ".json")
        guard let bytes = try? Data(contentsOf: file), let frame = try? JSONDecoder().decode(StoryWorldFrame.self, from: bytes),
              frame.cursor == cursor else { return nil }
        return frame
    }

    static func latest(_ id: UUID, through cutoff: Int? = nil, defaults: UserDefaults = .standard, root: URL? = nil) -> StoryWorldFrame? {
        var cursor = head(id, defaults: defaults)
        while let current = cursor, let frame = read(current, sessionID: id, root: root) {
            guard let cutoff, current.turn > cutoff else { return frame }
            guard let prior = frame.prior(through: cutoff), prior.turn < current.turn else { return nil }
            cursor = prior
        }
        return nil
    }

    /// Opening the yearbook only needs news. Skip all archived prose, portraits, actor
    /// plans and historical shot snapshots while following the complete chronological chain.
    private struct Bulletin: Decodable {
        let cursor: StoryWorldCursor
        let previous: StoryWorldCursor?
        let news: [StoryWorldEvent]
    }

    static func events(_ id: UUID, startingAt cursor: StoryWorldCursor?, includeUnrevealed: Bool,
                       root: URL? = nil) throws -> [StoryWorldEvent] {
        var next = cursor, events = [StoryWorldEvent]()
        while let current = next {
            try Task.checkCancellation()
            let url = directory(id, root: root).appendingPathComponent(current.key + ".json")
            guard let bytes = try? Data(contentsOf: url), let frame = try? JSONDecoder().decode(Bulletin.self, from: bytes),
                  frame.cursor == current else { throw StoryTaskProblem.changed }
            events += frame.news.reversed().filter { includeUnrevealed || $0.known }
            guard let prior = frame.previous, prior.turn < current.turn else { break }
            next = prior
        }
        return events
    }

    /// Write the node before changing any active cursor. If this fails, the saved story remains playable.
    static func stage(_ frame: StoryWorldFrame, sessionID id: UUID, expected: StoryWorldCursor?,
                      defaults: UserDefaults = .standard, root: URL? = nil) throws {
        let bytes = try JSONEncoder().encode(frame)
        try lock.withLock {
            guard head(id, defaults: defaults) == expected else { throw StoryTaskProblem.changed }
            let folder = directory(id, root: root)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: folder.appendingPathComponent(frame.cursor.key + ".json"), options: .atomic)
        }
    }

    static func revise(_ value: StoryWorldFrame, sessionID id: UUID, defaults: UserDefaults = .standard,
                       root: URL? = nil) throws {
        var copy = value
        copy.cursor = .init(turn: value.cursor.turn)
        try stage(copy, sessionID: id, expected: value.cursor, defaults: defaults, root: root)
        publish(copy.cursor, sessionID: id, defaults: defaults)
    }

    static func clone(from id: UUID, to child: UUID, through turn: Int, root: URL? = nil) throws {
        try lock.withLock {
            let fm = FileManager.default, source = directory(id, root: root), target = directory(child, root: root)
            guard fm.fileExists(atPath: source.path) else { return }
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for url in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isRegularFileKey,.isSymbolicLinkKey]) {
                guard let segment = url.lastPathComponent.split(separator: "-").first, let sequence = Int(segment),
                      sequence <= turn, url.pathExtension == "json" else { continue }
                let info = try url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                let destination = target.appendingPathComponent(url.lastPathComponent)
                do { try fm.linkItem(at: url, to: destination) }
                catch { try fm.copyItem(at: url, to: destination) }
            }
        }
    }

    static func clear(_ id: UUID, defaults: UserDefaults = .standard, root: URL? = nil) {
        lock.withLock {
            defaults.removeObject(forKey: prefix + id.uuidString)
            try? FileManager.default.removeItem(at: directory(id, root: root))
        }
    }

    /// Adding text-only director tags cannot change the facts of a saved turn. Store the corresponding
    /// paragraph anchors alongside the immutable scene, including for illustrations of an older turn.
    static func associate(_ updated: StoryTurn, with original: StoryTurn, sessionID id: UUID,
                          previousRevision: Int? = nil, defaults: UserDefaults = .standard, root: URL? = nil) {
        guard let frame = latest(id, through: original.sequence, defaults: defaults, root: root),
              frame.source?.contentDigest == StoryIllustrationSource(turn: original).contentDigest,
              let parsed = try? StorySceneRecorder.parse(text: updated.narration, sheets: [], settings: .load(defaults: defaults)),
              parsed.paragraphs == frame.stage.paragraphs,
              let data = try? JSONEncoder().encode(ImageIndex(positions: parsed.images, order: parsed.imageOrder,
                  annotation: previousRevision.map { Annotation(sessionID: id, turnID: original.id, previousRevision: $0) }))
        else { return }
        let url = imageIndex(for: StoryIllustrationSource(turn: updated), sessionID: id, root: root)
        try? data.write(to: url, options: .atomic)
    }

    // Only the insertion-only writer records this edge. Identical text after a
    // later edit or an index copied into another branch cannot authorize a reply.
    static func isDirectorAnnotation(_ tip: StoryTurn, in frame: StoryWorldFrame, sessionID: UUID,
                                     from previous: Int, to current: Int) -> Bool {
        guard current > previous, current - 1 == previous, frame.source?.turnID == tip.id,
              let note = index(.init(turn: tip), frame: frame, sessionID: sessionID)?.annotation else { return false }
        return note.previousRevision == previous && note.sessionID == sessionID && note.turnID == tip.id
    }

    /// Mirrors `associate(_:with:)` for prologue (turn 0) director image insertions.
    /// Keeps the rendered opening paragraphs invariant while letting concurrent turn-0
    /// cast indexing recognize that the revision increment came only from image tags.
    static func associateOpening(_ updated: StorySession, with original: StorySession,
                                 previousRevision: Int? = nil, defaults: UserDefaults = .standard, root: URL? = nil) {
        let id = original.id
        let chapterTitle = original.profile?.cast?.openingChapter?.title
        guard let originalText = original.displayOpening ?? original.customOpening,
              let updatedText = updated.displayOpening ?? updated.customOpening,
              let frame = latest(id, through: 0, defaults: defaults, root: root),
              frame.cursor.turn == 0,
              frame.source?.contentDigest == StoryIllustrationSource(opening: originalText, chapterTitle: chapterTitle).contentDigest,
              let parsed = try? StorySceneRecorder.parse(text: updatedText, sheets: [], settings: .load(defaults: defaults)),
              parsed.paragraphs == frame.stage.paragraphs,
              let data = try? JSONEncoder().encode(ImageIndex(positions: parsed.images, order: parsed.imageOrder,
                  annotation: previousRevision.map { Annotation(sessionID: id, turnID: id, previousRevision: $0) }))
        else { return }
        let url = imageIndex(for: StoryIllustrationSource(opening: updatedText, chapterTitle: chapterTitle), sessionID: id, root: root)
        try? data.write(to: url, options: .atomic)
    }

    static func isOpeningDirectorAnnotation(_ session: StorySession, in frame: StoryWorldFrame,
                                            from previous: Int, to current: Int, root: URL? = nil) -> Bool {
        guard current > previous, current - 1 == previous, frame.cursor.turn == 0,
              let updatedText = session.displayOpening ?? session.customOpening else { return false }
        let chapterTitle = session.profile?.cast?.openingChapter?.title
        let source = StoryIllustrationSource(opening: updatedText, chapterTitle: chapterTitle)
        guard let note = index(source, frame: frame, sessionID: session.id, root: root)?.annotation else { return false }
        return note.previousRevision == previous && note.sessionID == session.id && note.turnID == session.id
    }

    private static func imageIndex(for source: StoryIllustrationSource, sessionID id: UUID, root: URL?) -> URL {
        let digest = StoryIllustrationSource.digest(source.contentDigest).replacingOccurrences(of: "/", with: "_")
        return directory(id, root: root).appendingPathComponent("\(source.sequence)-images-\(digest).json")
    }

    static func positions(_ source: StoryIllustrationSource, frame: StoryWorldFrame, sessionID id: UUID,
                          root: URL? = nil) -> [Int]? {
        index(source, frame: frame, sessionID: id, root: root)?.positions
    }

    static func index(_ source: StoryIllustrationSource, frame: StoryWorldFrame, sessionID id: UUID,
                      root: URL? = nil) -> ImageIndex? {
        guard source.sequence == frame.cursor.turn, frame.source != nil else { return nil }
        if frame.source?.contentDigest == source.contentDigest {
            return .init(positions: frame.stage.images, order: frame.stage.imageOrder)
        }
        let url = imageIndex(for: source, sessionID: id, root: root)
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let index = try? JSONDecoder().decode(ImageIndex.self, from: data) { return index }
        guard let positions = try? JSONDecoder().decode([Int].self, from: data) else { return nil }
        return ImageIndex(positions: positions, order: nil)
    }
}
