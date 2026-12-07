import Foundation

public struct StoryActionTemplate: Identifiable, Codable, Equatable, Sendable {
    public enum Category: String, CaseIterable, Codable, Equatable, Sendable {
        case action
        case pacing
        case perspective
        case favorite

        public var displayTitle: String {
            switch self {
            case .action: return "动作神态"
            case .pacing: return "节奏推进"
            case .perspective: return "视角细节"
            case .favorite: return "我的收藏"
            }
        }
    }

    public enum InsertMode: Equatable, Sendable {
        case append
        case replace
    }

    public let id: String
    public var title: String
    public var text: String
    public var category: Category
    public let isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        text: String,
        category: Category = .favorite,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.title = title
        self.text = text
        self.category = category
        self.isBuiltIn = isBuiltIn
    }

    private static func builtIn(_ id: String, _ title: String, _ text: String, _ category: Category) -> Self {
        Self(id: id, title: title, text: text, category: category, isBuiltIn: true)
    }

    public static let builtInTemplates: [Self] = [
        builtIn("tpl-observe", "观察微表情", "（停顿片刻，不动声色地观察对方的神情与细微动作）", .action),
        builtIn("tpl-probe", "压低声音追问", "（压低声音，不动声色地试探追问其中的隐情）", .action),
        builtIn("tpl-inspect", "查看状态物件", "（留意四周动静，并检查随身物件与自身当前状态）", .action),
        builtIn("tpl-next-morning", "推进至次日", "【推进时间至次日清晨，自然衔接当前线索与人物状态】", .pacing),
        builtIn("tpl-slow-detail", "放慢细写氛围", "【放慢叙事节奏，细写环境光影、肢体动作与人物心理活动】", .pacing),
        builtIn("tpl-leave-space", "留白待回应", "（不再多言，静静等待对方先开口回应）", .pacing),
        builtIn("tpl-other-pov", "补写他人反应", "【切入旁观视角，描写在场其他角色此刻的真实神态与内心想法】", .perspective),
        builtIn("tpl-recap-clues", "梳理眼前线索", "（在心中暗自梳理方才听闻与亲见的线索，核对其中疑点）", .perspective)
    ]
}

public enum StoryActionTemplateStore {
    public static let favoritesKey = "story.actionTemplates.favorites.v1"
    private static let lock = NSLock()

    public static func favorites(defaults: UserDefaults = .standard) -> [StoryActionTemplate] {
        guard let data = defaults.data(forKey: favoritesKey),
              let list = try? JSONDecoder().decode([StoryActionTemplate].self, from: data) else {
            return []
        }
        return list
    }

    public static func allTemplates(defaults: UserDefaults = .standard) -> [StoryActionTemplate] {
        favorites(defaults: defaults) + StoryActionTemplate.builtInTemplates
    }

    @discardableResult
    public static func saveFavorite(_ template: StoryActionTemplate, defaults: UserDefaults = .standard) -> [StoryActionTemplate] {
        guard !template.isBuiltIn else { return favorites(defaults: defaults) }
        let title = template.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = template.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !text.isEmpty else { return favorites(defaults: defaults) }
        return lock.withLock {
            var list = favorites(defaults: defaults)
            let clean = StoryActionTemplate(id: template.id, title: title, text: text, category: .favorite, isBuiltIn: false)
            if let idx = list.firstIndex(where: { $0.id == clean.id }) {
                list[idx] = clean
            } else {
                list.insert(clean, at: 0)
            }
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: favoritesKey)
            }
            return list
        }
    }

    public static func deleteFavorite(id: String, defaults: UserDefaults = .standard) {
        lock.withLock {
            var list = favorites(defaults: defaults)
            list.removeAll { $0.id == id }
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: favoritesKey)
            }
        }
    }

    public static func insert(_ templateText: String, into currentDraft: String, mode: StoryActionTemplate.InsertMode) -> String {
        let addition = templateText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addition.isEmpty else { return currentDraft }
        switch mode {
        case .replace:
            return addition
        case .append:
            let existing = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if existing.isEmpty { return addition }
            if existing.contains(addition) { return currentDraft }
            let separator = existing.hasSuffix("\n") ? "" : "\n"
            return existing + separator + addition
        }
    }
}
