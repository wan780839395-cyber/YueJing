import Combine
import ReaderDomain
import SwiftUI

/// Hold the archive once. Rows and navigation paths carry only stable IDs.
/// Keep unprojected records for optimistic updates so a portrait completion
/// cannot be lost when a player saves a concurrently edited dossier.
final class StoryPeopleSnapshot: Sendable {
    let id = UUID()
    let directory: StoryPersonDirectory
    let originals: [UUID: StoryCharacterVisualSheet]
    let projected: [UUID: StoryCharacterVisualSheet]
    let visibleTurns: Set<Int>

    init(session: StorySession, turns: [StoryTurn]) {
        let saved = StoryCharacterVisualStore.load(sessionID: session.id)
        let sheets = StoryPeople.project(session: session, sheets: saved)
        originals = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        projected = Dictionary(uniqueKeysWithValues: sheets.map { ($0.id, $0) })
        directory = StoryPersonDirectory(sheets: sheets)
        visibleTurns = Set(turns.lazy.filter { !$0.isSystem }.map(\.sequence))
    }

    static func load(session: StorySession, turns: [StoryTurn]) async -> StoryPeopleSnapshot {
        StoryPeopleSnapshot(session: session, turns: turns)
    }

    func search(_ query: StoryPersonQuery) async -> [StoryPersonDirectory.Entry] {
        directory.results(query)
    }

    func save(sessionID: UUID, sheet: StoryCharacterVisualSheet, turn: Int) async throws {
        let referenced = sheet.dossier.relations.keys.compactMap { id in originals[id] == nil ? projected[id] : nil }
        try StoryCharacterVisualStore.editPerson(sessionID: sessionID, expected: originals[sheet.id],
                                                  replacement: sheet, turn: turn,
                                                  referenced: referenced, initialProjection: projected[sheet.id])
    }
}

@MainActor
final class StoryPeopleModel: ObservableObject {
    let session: StorySession
    let appearance: LibraryAppearance
    let genre: StoryWorldGenre
    private(set) var turns: [StoryTurn]
    let jump: ((Int) -> Void)?
    var turn: Int { turns.last?.sequence ?? 0 }
    @Published private(set) var snapshot: StoryPeopleSnapshot?
    @Published private(set) var revision = 0
    @Published private(set) var saving = false

    init(session: StorySession, turns: [StoryTurn], appearance: LibraryAppearance,
         genre: StoryWorldGenre, jump: ((Int) -> Void)?) {
        self.session = session
        self.appearance = appearance
        self.genre = genre
        self.turns = turns
        self.jump = jump
    }

    func reload() async {
        let value = await StoryPeopleSnapshot.load(session: session, turns: turns)
        guard !Task.isCancelled else { return }
        snapshot = value
    }

    func refresh() { revision &+= 1 }
    func advance(_ next: [StoryTurn]) {
        turns = next
        refresh()
    }

    func save(_ sheet: StoryCharacterVisualSheet, basedOn source: StoryPeopleSnapshot) async throws {
        guard !saving, source.projected[sheet.id] != nil else { throw StoryCharacterVisualStore.EditFailure.changed }
        saving = true
        defer { saving = false }
        try await source.save(sessionID: session.id, sheet: sheet, turn: turn)
    }

    func merge(sourceID: UUID, into targetID: UUID, preferredName: String? = nil) async throws {
        guard !saving else { throw StoryCharacterVisualStore.EditFailure.changed }
        saving = true
        defer { saving = false }
        try StoryCharacterVisualStore.mergePerson(sessionID: session.id, sourceID: sourceID, into: targetID,
                                                  preferredName: preferredName, turn: turn)
        await reload()
        refresh()
    }

    static func message(for error: Error) -> String {
        switch error {
        case StoryCharacterVisualStore.EditFailure.changed: "人物资料已有变化。请返回确认新内容后再编辑。"
        case StoryCharacterVisualStore.EditFailure.invalidName: "请输入人物姓名。"
        default: "未能保存人物资料，原有记录已保留。"
        }
    }

    @ViewBuilder
    func studio(for sheet: StoryCharacterVisualSheet) -> some View {
        StoryPortraitStudioSheet(sessionID: session.id, sheet: sheet, protagonistName: session.playerName,
                                 profile: sheet.isProtagonist ? session.profile : nil,
                                 worldGenre: genre, appearance: appearance, sourceSession: session)
    }
}

@MainActor
struct StoryPeopleSheet: View {
    private let turns: [StoryTurn]
    @StateObject private var model: StoryPeopleModel
    @State private var path: [UUID]
    @State private var isRescanning = false
    @State private var rescanStatus: String?
    @State private var rescanTask: Task<Void, Never>?
    @Environment(\.storyWorldAccess) private var worldAccess
    @Environment(\.dismiss) private var dismiss

    init(session: StorySession, turns: [StoryTurn], appearance: LibraryAppearance,
         genre: StoryWorldGenre, initialID: UUID?, jump: ((Int) -> Void)?) {
        self.turns = turns
        _model = StateObject(wrappedValue: StoryPeopleModel(session: session, turns: turns, appearance: appearance,
                                                           genre: genre, jump: jump))
        _path = State(initialValue: initialID.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if let rescanStatus {
                    HStack(spacing: 8) {
                        if isRescanning {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .foregroundStyle(model.appearance.accent)
                        }
                        Text(rescanStatus)
                            .font(.footnote)
                            .foregroundStyle(model.appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !isRescanning {
                            Button { self.rescanStatus = nil } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(model.appearance.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭提示")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(model.appearance.subtleSurface)
                    .accessibilityIdentifier("story.people.rescanStatus")
                }
                StoryPeopleList(model: model)
            }
            .navigationTitle("人物册")
            .toolbarBackground(model.appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(model.appearance.controlColorScheme, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let service = worldAccess.service(for: model.session.id), !model.session.isPureTavern {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            rescanCurrentScene(service: service)
                        } label: {
                            if isRescanning {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("重新识别", systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(isRescanning)
                        .accessibilityIdentifier("story.people.rescan")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("story.people.done")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                StoryPersonDetail(personID: id, model: model)
            }
        }
        .storySheetChrome(model.appearance)
        .onDisappear { rescanTask?.cancel() }
        .task(id: model.revision) { await model.reload() }
        .onChange(of: turns.last?.id) { _ in model.advance(turns) }
        .onReceive(NotificationCenter.default.publisher(for: StoryCharacterVisualStore.peopleDidChange)
            .receive(on: DispatchQueue.main)) { event in
            guard event.object as? UUID == model.session.id else { return }
            model.refresh()
        }
    }

    private func rescanCurrentScene(service: LibraryService) {
        guard !isRescanning else { return }
        isRescanning = true
        rescanStatus = "正在重新识别本幕人物…"
        rescanTask?.cancel()
        rescanTask = Task { @MainActor in
            defer {
                isRescanning = false
                rescanTask = nil
            }
            do {
                let updated = try await service.rescanCurrentSceneCast(sessionID: model.session.id)
                guard !Task.isCancelled else { return }
                rescanStatus = updated > 0
                    ? "已核对本幕人物，新增或更新 \(updated) 位。"
                    : "本幕人物已是最新，未发现遗漏。"
                model.refresh()
            } catch {
                if !Task.isCancelled {
                    rescanStatus = StoryAuxiliaryModelFailure.safeMessage(for: error)
                }
            }
        }
    }
}

@MainActor
private struct StoryPeopleList: View {
    @ObservedObject var model: StoryPeopleModel
    @State private var query = StoryPersonQuery()
    @State private var entries: [StoryPersonDirectory.Entry] = []
    @State private var displayed: Search?
    @State private var filters = false

    private struct Search: Equatable {
        let source: UUID?
        let query: StoryPersonQuery
    }

    var body: some View {
        let search = Search(source: model.snapshot?.id, query: query)
        VStack(spacing: 0) {
            controls(for: search)
            if let current = model.snapshot, displayed == search {
                results(current)
            } else {
                ProgressView("整理人物册").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(model.appearance.page.ignoresSafeArea())
        .task(id: search) {
            guard let current = model.snapshot else { return }
            let found = await current.search(search.query)
            guard !Task.isCancelled else { return }
            entries = found
            displayed = search
        }
        .sheet(isPresented: $filters) {
            if let current = model.snapshot {
                StoryPeopleFilters(query: $query, source: current, appearance: model.appearance)
            }
        }
    }

    private func controls(for search: Search) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("姓名或已知别名", text: $query.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("story.people.search")
                if !query.search.isEmpty {
                    Button { query.search = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.leading, 12)
            .frame(minHeight: 44)
            .background(model.appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(StoryPersonShelf.allCases, id: \.self) { shelf in
                        let selected = shelf == query.shelf
                        Button { query.shelf = shelf } label: {
                            Text(shelf.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(selected ? model.appearance.accent : model.appearance.foreground)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(selected ? model.appearance.accentSoft : model.appearance.subtleSurface,
                                            in: Capsule())
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("story.people.shelf." + shelf.rawValue)
                    }
                }
                .padding(.horizontal, 16)
            }
            .accessibilityIdentifier("story.people.shelves")
            StoryFittingRow {
                Text(displayed == search ? "\(entries.count) 人" : "整理中")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("story.people.count")
                Spacer(minLength: 4)
                Picker("排列", selection: $query.sort) {
                    ForEach(StoryPersonOrder.allCases, id: \.self) { order in Text(order.title).tag(order) }
                }
                .pickerStyle(.menu)
                Button { filters = true } label: {
                    Label("筛选", systemImage: "line.3.horizontal.decrease.circle")
                        .frame(minHeight: 44)
                }
                .disabled(model.snapshot == nil)
                .accessibilityIdentifier("story.people.filter")
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func results(_ current: StoryPeopleSnapshot) -> some View {
        if entries.isEmpty {
            VStack(spacing: 10) {
                Text("没有符合条件的人物").font(.subheadline)
                Button("清除筛选") { query = .init() }.frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(entries) { entry in
                NavigationLink(value: entry.id) {
                    StoryPersonRow(entry: entry, path: current.directory.people[entry.id]?.portraitDisplayPath,
                                   firstSeen: query.sort == .firstSeen, appearance: model.appearance)
                }
                .listRowBackground(model.appearance.surface)
                .accessibilityIdentifier("story.people.person." + entry.id.uuidString)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("story.people.list")
        }
    }
}

@MainActor
private struct StoryPersonRow: View {
    let entry: StoryPersonDirectory.Entry
    let path: String?
    let firstSeen: Bool
    let appearance: LibraryAppearance
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 14) {
            StoryCachedLocalImageView(path: path, maxPixelSize: Int(70 * displayScale), alignment: .top) {
                ZStack {
                    LinearGradient(colors: [appearance.accentSoft, appearance.elevatedSurface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(entry.name.prefix(1))).font(.system(.title3, design: .serif)).foregroundStyle(appearance.accent)
                }
            }
            .frame(width: 52, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(entry.name).font(.system(.headline, design: .serif))
                    if entry.pinned { Image(systemName: "pin.fill").foregroundStyle(appearance.accent).accessibilityLabel("已置顶") }
                    if entry.isMinorTransient {
                        Text("路人")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(appearance.subtleSurface, in: Capsule())
                    } else if entry.archived {
                        Image(systemName: "archivebox").foregroundStyle(.secondary).accessibilityLabel("已收纳")
                    }
                }
                if !entry.subtitle.isEmpty { Text(entry.subtitle).font(.subheadline).foregroundStyle(.secondary) }
                if let turn = firstSeen ? entry.firstSeen : entry.lastSeen {
                    Text((firstSeen ? "初识" : "最近登场") + (turn > 0 ? " · 第\(turn)幕" : " · 开局"))
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private struct StoryPeopleFilters: View {
    @Binding var query: StoryPersonQuery
    let source: StoryPeopleSnapshot
    let appearance: LibraryAppearance
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !source.directory.factions.isEmpty || !source.directory.relations.isEmpty || !source.directory.groups.isEmpty {
                    Section("人物") {
                        if !source.directory.factions.isEmpty { choices("势力", source.directory.factions, $query.faction) }
                        if !source.directory.relations.isEmpty { choices("关系", source.directory.relations, $query.relation) }
                        if !source.directory.groups.isEmpty { choices("分组", source.directory.groups, $query.group) }
                    }
                    .listRowBackground(appearance.surface)
                }
                Section("近况") {
                    status("生死", $query.life)
                    status("在场", $query.presence)
                    status("同行", $query.companionship)
                }
                .listRowBackground(appearance.surface)
                Section {
                    Button("清除筛选") { query = .init() }
                }
                .listRowBackground(appearance.surface)
            }
            .storyToolSurface(appearance)
            .tint(appearance.accent)
            .navigationTitle("筛选人物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .storySheetChrome(appearance)
    }

    private func choices(_ label: String, _ values: [String], _ binding: Binding<String>) -> some View {
        Picker(label, selection: binding) {
            Text("不限").tag("")
            ForEach(values, id: \.self) { Text($0).tag($0) }
        }
    }

    private func status<T: StoryPersonChoice>(_ label: String, _ binding: Binding<T?>) -> some View {
        Picker(label, selection: binding) {
            Text("不限").tag(T?.none)
            ForEach(Array(T.allCases), id: \.self) { choice in Text(choice.title).tag(Optional(choice)) }
        }
    }
}
