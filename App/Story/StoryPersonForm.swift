import ReaderDomain
import SwiftUI

@MainActor
struct StoryPersonForm: View {
    @MainActor private final class Draft: ObservableObject {
        @Published var sheet: StoryCharacterVisualSheet
        @Published var aliases: String
        @Published var groups: String
        @Published var reason = ""

        init(page: StoryPersonPage) {
            let initial = page.source.projected[page.id] ?? page.sheet
            sheet = initial
            aliases = initial.aliases.joined(separator: "、")
            groups = initial.dossier.groups.joined(separator: "、")
        }
    }

    let page: StoryPersonPage
    @ObservedObject var model: StoryPeopleModel
    @StateObject private var draft: Draft

    init(page: StoryPersonPage, model: StoryPeopleModel) {
        self.page = page
        self.model = model
        _draft = StateObject(wrappedValue: Draft(page: page))
    }

    var body: some View {
        StoryPersonEditFrame(page: page, model: model, title: "编辑人物", ready: true, prepare: prepare) {
            Section("称呼与分组") {
                Text(page.sheet.name).font(.headline)
                TextField("已知别名，用顿号分隔", text: $draft.aliases, axis: .vertical)
                    .accessibilityIdentifier("story.people.aliases")
                TextField("分组，用顿号分隔", text: $draft.groups, axis: .vertical)
                    .accessibilityIdentifier("story.people.groups")
                TextField("角色定位", text: $draft.sheet.roleTag, axis: .vertical)
            }
            .listRowBackground(model.appearance.surface)
            Section("人物近况") {
                status("生死", $draft.sheet.dossier.life)
                status("在场", $draft.sheet.dossier.presence)
                if !page.sheet.isProtagonist { status("同行", $draft.sheet.dossier.companionship) }
            }
            .listRowBackground(model.appearance.surface)
            Section("外貌与装扮") {
                TextField("整体外貌描写（无需逐项拆分五官发色，直接写整段即可）", text: $draft.sheet.appearanceTokens, axis: .vertical)
                TextField("常驻服饰", text: $draft.sheet.outfitTokens, axis: .vertical)
                TextField("武器与随身物品", text: $draft.sheet.weaponAndPropsTokens, axis: .vertical)
            }
            .listRowBackground(model.appearance.surface)
            Section {
                StoryPersonDossierEditor(dossier: $draft.sheet.dossier, appearance: model.appearance)
            }
            .listRowBackground(model.appearance.surface)
            Section("经历") {
                TextField("公开记录这次变化的原因（选填）", text: $draft.reason, axis: .vertical)
            }
            .listRowBackground(model.appearance.surface)
        }
    }

    private func prepare() -> StoryCharacterVisualSheet {
        var sheet = draft.sheet
        sheet.aliases = StoryPeople.names(draft.aliases)
        sheet.dossier.groups = StoryPeople.names(draft.groups)
        sheet.dossier.recordEdit(from: page.sheet.dossier, turn: model.turn,
                                 reason: draft.reason.trimmingCharacters(in: .whitespacesAndNewlines))
        return sheet
    }

    private func status<T: StoryPersonChoice>(_ label: String, _ binding: Binding<T>) -> some View {
        Picker(label, selection: binding) {
            ForEach(Array(T.allCases), id: \.self) { choice in Text(choice.title).tag(choice) }
        }
    }
}

@MainActor
struct StoryPersonBondForm: View {
    let page: StoryPersonPage
    @ObservedObject var model: StoryPeopleModel
    @State private var target: UUID?
    @State private var fields: [String: String]
    @State private var reason = ""
    @State private var choosing = false

    init(page: StoryPersonPage, model: StoryPeopleModel, target: UUID?) {
        self.page = page
        self.model = model
        _target = State(initialValue: target)
        _fields = State(initialValue: Self.values(page, target))
    }

    private static func values(_ page: StoryPersonPage, _ id: UUID?) -> [String: String] {
        guard let id, let bond = page.sheet.dossier.relations[id] else { return [:] }
        return Dictionary(uniqueKeysWithValues: StoryPersonAxis.allCases.map { ($0.rawValue, bond[$0]) })
    }

    var body: some View {
        StoryPersonEditFrame(page: page, model: model, title: "编辑关系", ready: target != nil, prepare: prepare) {
            Section("从" + page.sheet.name + "的视角") {
                Button { choosing = true } label: {
                    Label(target.flatMap { page.source.directory.people[$0]?.name } ?? "选择人物", systemImage: "person.2")
                }
                .accessibilityIdentifier("story.people.choosePerson")
            }
            .listRowBackground(model.appearance.surface)
            if target != nil {
                Section("可以同时信任与戒备，留空表示未记录") {
                    ForEach(StoryPersonAxis.allCases, id: \.self) { axis in
                        TextField(axis.title, text: Binding(
                            get: { fields[axis.rawValue] ?? "" },
                            set: { fields[axis.rawValue] = $0 }
                        ), axis: .vertical)
                        .accessibilityIdentifier("story.people.bond." + axis.rawValue)
                    }
                }
                .listRowBackground(model.appearance.surface)
                Section("经历") {
                    TextField("关系变化的原因（选填）", text: $reason, axis: .vertical)
                }
                .listRowBackground(model.appearance.surface)
            }
        }
        .sheet(isPresented: $choosing) {
            StoryPersonChooser(page: page, appearance: model.appearance) { id in
                if target != id {
                    target = id
                    fields = Self.values(page, id)
                    reason = ""
                }
                choosing = false
            }
        }
    }

    private func prepare() -> StoryCharacterVisualSheet {
        var sheet = page.source.projected[page.id] ?? page.sheet
        if let target { sheet.dossier.updateBond(to: target, values: fields, turn: model.turn, reason: reason) }
        return sheet
    }
}

@MainActor
private struct StoryPersonChooser: View {
    let page: StoryPersonPage
    let appearance: LibraryAppearance
    let choose: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var results: [StoryPersonDirectory.Entry] = []

    var body: some View {
        NavigationStack {
            List(results) { item in
                Button { choose(item.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline)
                        if !item.subtitle.isEmpty { Text(item.subtitle).font(.footnote).foregroundStyle(appearance.secondary) }
                        if let first = item.firstSeen { Text("初识 · 第\(first)幕").font(.caption).foregroundStyle(appearance.secondary) }
                    }
                }
                .listRowBackground(appearance.surface)
            }
            .storyToolSurface(appearance)
            .tint(appearance.accent)
            .searchable(text: $search, prompt: "姓名或已知别名")
            .navigationTitle("选择人物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task(id: search) {
                var query = StoryPersonQuery()
                query.search = search
                let values = await page.source.search(query)
                guard !Task.isCancelled else { return }
                results = values.filter { $0.id != page.id }
            }
        }
    }
}

@MainActor
private struct StoryPersonEditFrame<Content: View>: View {
    let page: StoryPersonPage
    @ObservedObject var model: StoryPeopleModel
    let title: String
    let ready: Bool
    let prepare: () -> StoryCharacterVisualSheet
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var message = ""
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form { content() }
                .scrollDismissesKeyboard(.interactively)
                .storyToolSurface(model.appearance)
                .tint(model.appearance.accent)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }.disabled(task != nil)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存", action: save)
                            .disabled(!ready || model.saving || task != nil)
                            .accessibilityIdentifier("story.people.save")
                    }
                }
        }
        .interactiveDismissDisabled(task != nil)
        .alert("暂未保存", isPresented: $failed) {
            Button("知道了", role: .cancel) {}
        } message: { Text(message) }
        .onDisappear { task?.cancel() }
    }

    private func save() {
        let updated = prepare()
        task = Task { @MainActor in
            defer { task = nil }
            do {
                try await model.save(updated, basedOn: page.source)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                message = StoryPeopleModel.message(for: error)
                failed = true
            }
        }
    }
}
