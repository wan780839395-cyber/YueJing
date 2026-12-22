import ReaderDomain
import SwiftUI

/// Retain one immutable source until a modal editor is saved or closed. Keeping
/// the complete value out of the navigation path is important on older SwiftUI.
@MainActor
final class StoryPersonPage {
    let source: StoryPeopleSnapshot
    let sheet: StoryCharacterVisualSheet
    var id: UUID { sheet.id }

    init?(id: UUID, source: StoryPeopleSnapshot?) {
        guard let source, let sheet = source.directory.people[id] else { return nil }
        self.source = source
        self.sheet = sheet
    }
}

@MainActor
struct StoryPersonDetail: View {
    let personID: UUID
    @ObservedObject var model: StoryPeopleModel

    var body: some View {
        Group {
            if let page = StoryPersonPage(id: personID, source: model.snapshot) {
                StoryPersonProfile(page: page, model: model)
                    .navigationTitle(page.sheet.name)
                    .navigationBarTitleDisplayMode(.inline)
            } else if model.snapshot == nil {
                ProgressView("打开人物档案")
            } else {
                Text("当前剧情中暂无此人。").foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
private struct StoryPersonProfile: View {
    private enum Panel: String, CaseIterable {
        case profile = "档案", status = "近况", bonds = "羁绊", history = "经历"
    }

    private struct Route: Identifiable {
        let id = UUID()
        enum Content { case edit, bond(UUID?), portrait, merge }
        let content: Content
        let page: StoryPersonPage
    }

    let page: StoryPersonPage
    @ObservedObject var model: StoryPeopleModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @State private var panel: Panel = .profile
    @State private var route: Route?
    @State private var error: String?
    @State private var mutation: Task<Void, Never>?
    @State private var latestMention = 0

    var body: some View {
        List {
            header
                .listRowBackground(model.appearance.surface)
            Section {
                switch panel {
                case .profile: StoryPersonFacts(page: page)
                case .status: StoryPersonStatus(page: page)
                case .bonds:
                    StoryPersonBonds(page: page) { id in route = Route(content: .bond(id), page: page) }
                case .history: StoryPersonHistory(page: page, model: model, latest: latestMention)
                }
            } header: {
                if typeSize >= .xxLarge {
                    panelPicker.pickerStyle(.menu).textCase(nil)
                } else {
                    panelPicker.pickerStyle(.segmented).textCase(nil)
                }
            }
            if panel == .profile && !page.sheet.dossier.isArchived && page.sheet.dossier.life != .deceased {
                Section { StoryWorldAssistButton(sessionID: model.session.id, characterID: page.id) }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        }
        .storyToolSurface(model.appearance)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("编辑") { route = Route(content: .edit, page: page) }
                    .disabled(model.saving)
                    .accessibilityIdentifier("story.people.edit")
            }
        }
        .sheet(item: $route, onDismiss: { model.refresh() }) { value in
            switch value.content {
            case .edit: StoryPersonForm(page: value.page, model: model)
            case .bond(let other): StoryPersonBondForm(page: value.page, model: model, target: other)
            case .portrait: model.studio(for: value.page.sheet)
            case .merge:
                StoryPersonMergeSheet(page: value.page, model: model) {
                    route = nil
                    dismiss()
                }
            }
        }
        .onDisappear { mutation?.cancel() }
        .task(id: panel == .history ? page.source.id : nil) {
            guard panel == .history else { return }
            let value = await StoryHandFanCharacterDeckOverlay.findLastMention(
                names: page.source.directory.unambiguousNames(for: page.id), turns: model.turns)
            guard !Task.isCancelled else { return }
            latestMention = value
        }
    }

    private var panelPicker: some View {
        Picker("人物详情", selection: $panel) {
            ForEach(Panel.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
        }
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return Section {
            layout {
                Button { route = Route(content: .portrait, page: page) } label: {
                    StoryCachedLocalImageView(path: page.sheet.portraitDisplayPath, maxPixelSize: Int(144 * displayScale),
                                              alignment: .top) {
                        ZStack {
                            LinearGradient(colors: [model.appearance.accentSoft, model.appearance.elevatedSurface],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            Text(String(page.sheet.name.prefix(1))).font(.system(.largeTitle, design: .serif))
                        }
                    }
                    .frame(width: 96, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("形象演变与定妆")
                StoryPersonSummary(page: page)
            }
            StoryPortraitStatusLine(sessionID: model.session.id, sheet: page.sheet, appearance: model.appearance)
            Button { route = Route(content: .portrait, page: page) } label: {
                Label("形象演变与定妆", systemImage: "person.crop.rectangle")
                    .frame(minHeight: 44)
            }
                .accessibilityIdentifier("story.people.portraits")
            if !page.sheet.isProtagonist {
                if page.sheet.dossier.isMinorTransient {
                    Button { promoteFromMinor() } label: {
                        Label("转正到正式人物册", systemImage: "person.badge.plus")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.saving)
                    .accessibilityIdentifier("story.people.promote")
                }
                StoryFittingRow(spacing: 16) {
                    Button { change(\.isPinned) } label: {
                        Label(page.sheet.dossier.isPinned ? "取消置顶" : (StoryPeople.handScope(for: page.sheet) == nil ? "置顶" : "置顶到常用"),
                              systemImage: page.sheet.dossier.isPinned ? "pin.fill" : "pin")
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("story.people.pin")
                    Spacer()
                    Button { change(\.isArchived) } label: {
                        Label(page.sheet.dossier.isArchived ? "移出收纳" : "收纳", systemImage: "archivebox")
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("story.people.archive")
                }
                .buttonStyle(.borderless)
                .disabled(model.saving)
                if mergeTargets.isEmpty == false {
                    Button { route = Route(content: .merge, page: page) } label: {
                        Label("合并到已有角色", systemImage: "arrow.triangle.merge")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.saving)
                    .accessibilityIdentifier("story.people.merge")
                }
            }
        } footer: {
            if page.sheet.dossier.life == .deceased { Text("故人册保留此人的形象、关系和经历。") }
            else if page.sheet.dossier.isMinorTransient { Text("当前为暂记路人，不会刷屏正式人物册。再次登场、揭示真名或点击「转正」后将自动进入正式人物册。") }
            else if page.sheet.dossier.isArchived { Text("已收纳。移出收纳后，可以在「全部手牌」里找到。") }
            else if !page.sheet.isProtagonist {
                if page.sheet.dossier.isPinned {
                    Text("已置顶到常用手牌。置顶只影响展示，不改变人物状态。")
                } else if StoryPeople.handScope(for: page.sheet) == .common {
                    Text("当前在场或同行，已列入常用手牌。置顶后，离队时也能在这里找到。")
                } else {
                    Text("可在「全部手牌」里查看。置顶后也会出现在常用手牌，不改变剧情中的位置和关系。")
                }
            }
        }
    }

    private var mergeTargets: [StoryCharacterVisualSheet] {
        page.source.directory.people.values
            .filter { $0.id != page.id && !$0.isProtagonist }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func promoteFromMinor() {
        guard var replacement = page.source.projected[page.id], !model.saving else { return }
        replacement.dossier.significance = .major
        replacement.dossier.isArchived = false
        error = nil
        mutation = Task { @MainActor in
            do { try await model.save(replacement, basedOn: page.source) }
            catch is CancellationError { return }
            catch { self.error = StoryPeopleModel.message(for: error) }
        }
    }

    private func change(_ field: WritableKeyPath<StoryPersonDossier, Bool>) {
        guard var replacement = page.source.projected[page.id], !model.saving else { return }
        replacement.dossier[keyPath: field].toggle()
        if field == \.isArchived && !replacement.dossier.isArchived && replacement.dossier.significance == .minor {
            replacement.dossier.significance = .major
        }
        error = nil
        mutation = Task { @MainActor in
            do { try await model.save(replacement, basedOn: page.source) }
            catch is CancellationError { return }
            catch { self.error = StoryPeopleModel.message(for: error) }
        }
    }
}

@MainActor
private struct StoryPersonMergeSheet: View {
    let page: StoryPersonPage
    @ObservedObject var model: StoryPeopleModel
    let onMerged: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTargetID: UUID?
    @State private var useSourceName = false
    @State private var error: String?

    private var targets: [StoryCharacterVisualSheet] {
        page.source.directory.people.values
            .filter { $0.id != page.id && !$0.isProtagonist }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var selectedTarget: StoryCharacterVisualSheet? {
        guard let selectedTargetID else { return nil }
        return targets.first { $0.id == selectedTargetID }
    }

    private var preferredName: String? {
        guard let target = selectedTarget else { return nil }
        return useSourceName ? page.sheet.name : target.name
    }

    private func defaultUseSourceName(for target: StoryCharacterVisualSheet) -> Bool {
        // Automatically prefer the revealed real name (`firstPublicTitle == nil`) over an unnamed title.
        page.sheet.firstPublicTitle == nil && target.firstPublicTitle != nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("将「\(page.sheet.name)」并入下方选中的角色档案。另一方的称呼会自动保留为别名，较丰富的外观与经历会合并补充，且不会覆盖目标角色已锁定的字段。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(model.appearance.surface)
                if let error {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    .listRowBackground(model.appearance.surface)
                }
                Section("选择目标角色") {
                    ForEach(targets) { target in
                        let isSelected = selectedTargetID == target.id
                        Button {
                            selectedTargetID = target.id
                            useSourceName = defaultUseSourceName(for: target)
                            error = nil
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(target.name).font(.headline).foregroundStyle(.primary)
                                    if !target.aliases.isEmpty {
                                        Text("别名：" + target.aliases.joined(separator: "、"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? model.appearance.accent : .secondary)
                            }
                            .frame(minHeight: 44)
                        }
                        .disabled(model.saving)
                    }
                }
                .listRowBackground(model.appearance.surface)
                if let target = selectedTarget {
                    let finalName = useSourceName ? page.sheet.name : target.name
                    let aliasName = useSourceName ? target.name : page.sheet.name
                    Section("合并后保留主名称") {
                        Picker("主名称", selection: $useSourceName) {
                            Text(target.name).tag(false)
                            Text(page.sheet.name).tag(true)
                        }
                        .pickerStyle(.segmented)
                        Text("合并后档案主名将定为「\(finalName)」，「\(aliasName)」会保留为别名。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { @MainActor in
                                do {
                                    try await model.merge(sourceID: page.id, into: target.id, preferredName: preferredName)
                                    onMerged()
                                } catch {
                                    self.error = StoryPeopleModel.message(for: error)
                                }
                            }
                        } label: {
                            Label("确认合并为「\(finalName)」", systemImage: "arrow.triangle.merge")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.saving)
                    }
                    .listRowBackground(model.appearance.surface)
                }
            }
            .storyToolSurface(model.appearance)
            .navigationTitle("合并重复角色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .storySheetChrome(model.appearance)
    }
}

@MainActor
private struct StoryPersonSummary: View {
    let page: StoryPersonPage
    var body: some View {
        let d = page.sheet.dossier
        VStack(alignment: .leading, spacing: 6) {
            Text(page.sheet.name).font(.system(.title3, design: .serif).weight(.semibold))
            let social = [d.faction, d.identity.isEmpty ? page.sheet.roleTag : d.identity].filter { !$0.isEmpty }
            if !social.isEmpty { Text(social.joined(separator: " · ")).font(.subheadline) }
            let identity = [d.gender, d.species, d.realm].filter { !$0.isEmpty }
            if !identity.isEmpty { Text(identity.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
            if !page.sheet.isProtagonist { Text("羁绊 · " + page.sheet.favorabilityTier.displayTitle).font(.footnote) }
            if d.life != .unknown && d.life != .alive { Text(d.life.title).font(.caption.weight(.semibold)) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private struct StoryPersonFacts: View {
    let page: StoryPersonPage

    private static let identityFields: [StoryPersonField] = [.gender, .age, .apparentAge, .species, .birthday]
    private static let backgroundFields: [StoryPersonField] = [.identity, .faction, .occupation, .realm, .mentor]
    private static let appearanceDetailFields: [StoryPersonField] = [.face, .body, .skin, .hairColor, .eyeColor, .marks, .hairstyle, .accessories, .belongings]
    private static let personalityFields: [StoryPersonField] = [.personality, .innerSelf, .habits, .speech, .likes, .dislikes, .strengths, .flaws]
    private static let historyFields: [StoryPersonField] = [.past, .goal, .ambition, .obsession, .attachment, .values, .skills, .regret, .memories]

    var body: some View {
        let sheet = page.sheet
        let d = sheet.dossier
        if !sheet.aliases.isEmpty { StoryPersonLine(title: "已知别名", text: sheet.aliases.joined(separator: "、")) }
        if !d.groups.isEmpty { StoryPersonLine(title: "分组", text: d.groups.joined(separator: "、")) }
        compactBlock(title: "基本身份", fields: Self.identityFields, in: d)
        appearanceBlock(sheet: sheet)
        compactBlock(title: "来历与身份", fields: Self.backgroundFields, in: d)
        compactBlock(title: "性情与言行", fields: Self.personalityFields, in: d)
        compactBlock(title: "经历与志向", fields: Self.historyFields, in: d)
        ForEach(d.customFields.keys.sorted(), id: \.self) { key in
            StoryPersonLine(title: key, text: d.customFields[key] ?? "")
        }
        if sheet.bodyIdentity == nil { StoryPersonLine(title: "备注", text: sheet.notes) }
    }

    @ViewBuilder
    private func appearanceBlock(sheet: StoryCharacterVisualSheet) -> some View {
        let holistic = sheet.appearanceTokens.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = Self.appearanceDetailFields.compactMap { field -> String? in
            guard let fact = sheet.dossier.fact(field), !fact.value.isEmpty else { return nil }
            let lockMark = sheet.dossier.isLocked(field) ? "🔒" : ""
            return "\(field.title)\(lockMark)：\(fact.value)"
        }
        if !holistic.isEmpty {
            StoryPersonLine(title: "外貌形象", text: holistic)
        }
        if !details.isEmpty {
            StoryPersonLine(title: holistic.isEmpty ? "外貌形象" : "外貌细节", text: details.joined(separator: " · "))
        }
    }

    @ViewBuilder
    private func compactBlock(title: String, fields: [StoryPersonField], in dossier: StoryPersonDossier) -> some View {
        let filled = fields.compactMap { field -> (StoryPersonField, StoryPersonFact)? in
            guard let fact = dossier.fact(field), !fact.value.isEmpty else { return nil }
            return (field, fact)
        }
        if !filled.isEmpty {
            let lines = filled.map { field, fact in
                let badge = dossier.isLocked(field) ? "（已锁定）" : ""
                return "\(field.title)：\(fact.value)\(badge)"
            }
            StoryPersonLine(title: title, text: lines.joined(separator: "\n"))
        }
    }
}

@MainActor
private struct StoryPersonStatus: View {
    let page: StoryPersonPage

    var body: some View {
        let sheet = page.sheet
        let d = sheet.dossier
        StoryPersonLine(title: "生死", text: d.life.title)
        if d.life != .deceased {
            StoryPersonLine(title: "在场", text: d.presence.title)
            if !sheet.isProtagonist { StoryPersonLine(title: "同行", text: d.companionship.title) }
        }
        ForEach(StoryPersonField.sections.last?.fields ?? [], id: \.self) { field in
            StoryPersonLine(title: field.title, text: d[field])
        }
        StoryPersonLine(title: "衣着", text: sheet.outfitTokens)
        StoryPersonLine(title: "随身物品", text: sheet.weaponAndPropsTokens)
        StoryPersonLine(title: "最近变化", text: sheet.lastChangeNote)
    }
}

@MainActor
private struct StoryPersonBonds: View {
    let page: StoryPersonPage
    let edit: (UUID?) -> Void

    var body: some View {
        if !page.sheet.isProtagonist {
            StoryPersonLine(title: "对主角的印象", text: page.sheet.favorabilityImpression)
            StoryPersonLine(title: "变化缘由", text: page.sheet.favorabilityReason)
        }
        ForEach(page.sheet.dossier.relations.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
            if let other = page.source.directory.people[id], let bond = page.sheet.dossier.relations[id] {
                VStack(alignment: .leading) {
                    NavigationLink(value: id) { Text(other.name).font(.headline) }
                    Text(bond.description).font(.subheadline)
                    Button("编辑关系") { edit(id) }.buttonStyle(.borderless).frame(minHeight: 44)
                }
            }
        }
        if page.source.directory.count > 1 {
            Button("记录一段关系") { edit(nil) }.accessibilityIdentifier("story.people.bond")
        }
    }
}

@MainActor
private struct StoryPersonHistory: View {
    let page: StoryPersonPage
    @ObservedObject var model: StoryPeopleModel
    let latest: Int

    var body: some View {
        let d = page.sheet.dossier
        if let first = d.firstSeenTurn { milestone("初识", turn: first) }
        if let last = d.lastSeenTurn, last != d.firstSeenTurn { milestone("最近登场", turn: last) }
        if latest > 0, latest != d.lastSeenTurn { milestone("最近提及", turn: latest) }
        ForEach(d.history.reversed()) { entry in
            VStack(alignment: .leading, spacing: 6) {
                milestone(entry.origin.title, turn: entry.turn)
                if let target = entry.targetID, let other = page.source.directory.people[target] {
                    Text("与" + other.name).font(.caption.weight(.medium))
                }
                if !entry.summary.isEmpty { Text(entry.summary).font(.subheadline) }
                if !entry.reason.isEmpty { Text(entry.reason).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        if d.firstSeenTurn == nil && d.lastSeenTurn == nil && latest == 0 && d.history.isEmpty {
            Text("尚未记录公开经历。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func milestone(_ title: String, turn: Int) -> some View {
        let label = title + (turn > 0 ? " · 第\(turn)幕" : " · 开局")
        if let jump = model.jump, turn > 0, page.source.visibleTurns.contains(turn) {
            Button { jump(turn) } label: { Label(label, systemImage: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .accessibilityLabel("回看" + label)
        } else { Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
    }
}

@MainActor
private struct StoryPersonLine: View {
    let title: String
    let text: String

    var body: some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
