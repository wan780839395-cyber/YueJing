import Foundation
import ReaderDomain
import SwiftUI

// MARK: - 1. In-Session Character Dossier Sheet (局内角色档案卡)

@MainActor
struct StoryCharacterProfileSheet: View {
    let session: StorySession
    let appearance: LibraryAppearance
    let onSave: @MainActor (StoryCharacterProfile) async throws -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var worldGenre: String
    @State private var identity: String
    @State private var personality: String
    @State private var background: String
    @State private var entryHook: String
    @State private var traitItems: [TraitRow]
    @State private var newTraitKey: String = ""
    @State private var newTraitValue: String = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    private struct TraitRow: Identifiable, Equatable {
        let id: UUID
        var key: String
        var value: String
    }

    init(
        session: StorySession,
        appearance: LibraryAppearance,
        onSave: @escaping @MainActor (StoryCharacterProfile) async throws -> Void
    ) {
        self.session = session
        self.appearance = appearance
        self.onSave = onSave
        let existing = session.profile ?? StoryCharacterProfile()
        _worldGenre = State(initialValue: existing.worldGenre)
        _identity = State(initialValue: existing.identity)
        _personality = State(initialValue: existing.personality)
        _background = State(initialValue: existing.background)
        _entryHook = State(initialValue: existing.entryHook)
        let sortedTraits = existing.traits.keys.sorted().map {
            TraitRow(id: UUID(), key: $0, value: existing.traits[$0] ?? "")
        }
        _traitItems = State(initialValue: sortedTraits)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerBanner

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(appearance.sealAccent)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    coreFieldsCard
                    traitsCard
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("本局角色档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(isSaving ? "保存中…" : "保存") {
                        commitProfile()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .disabled(isSaving)
                    .accessibilityIdentifier("story.profile.save")
                }
            }
        }
        .accessibilityIdentifier("story.profile.sheet")
    }

    private var headerBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(session.roleName)
                    .font(.headline)
                    .foregroundStyle(appearance.foreground)
                Text(session.roleKind == .canon ? "原著角色" : "原创角色")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appearance.accentSoft, in: Capsule())
            }
            Text("修改后将立即同步到后续每一回合的防 OOC 角色锚点，不影响已有剧情记录。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var coreFieldsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField(title: "作品世界观题材", text: $worldGenre, multiline: false, id: "story.profile.genre")
            labeledField(title: "身份与立场", text: $identity, multiline: true, id: "story.profile.identity")
            labeledField(title: "核心性格与语态", text: $personality, multiline: true, id: "story.profile.personality")
            labeledField(title: "出身来历", text: $background, multiline: true, id: "story.profile.background")
            labeledField(title: "入场契机 / 当前目标", text: $entryHook, multiline: true, id: "story.profile.entryHook")
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var traitsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("细化特征维度（性别、年龄、境界、特质等）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(traitItems.count) 项")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }

            ForEach($traitItems) { $item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("", text: $item.key)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Button {
                            traitItems.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                        }
                        .buttonStyle(.plain)
                    }
                    TextField("", text: $item.value, axis: .vertical)
                        .font(.caption)
                        .lineLimit(1...4)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(10)
                .background(appearance.page.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("新增维度")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("维度名").font(.caption2).foregroundStyle(appearance.secondary)
                        TextField("", text: $newTraitKey)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .frame(maxWidth: 120)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("设定内容").font(.caption2).foregroundStyle(appearance.secondary)
                        TextField("", text: $newTraitValue)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                Button {
                    let k = newTraitKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let v = newTraitValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !k.isEmpty, !v.isEmpty else { return }
                    traitItems.append(TraitRow(id: UUID(), key: k, value: v))
                    newTraitKey = ""
                    newTraitValue = ""
                    StoryHaptics.selection()
                } label: {
                    Label("添加维度", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(
                    newTraitKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || newTraitValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .accessibilityIdentifier("story.profile.addTrait")
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func labeledField(title: String, text: Binding<String>, multiline: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
            if multiline {
                TextField("", text: text, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier(id)
            } else {
                TextField("", text: text)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier(id)
            }
        }
    }

    private func commitProfile() {
        var traitsDict: [String: String] = [:]
        for row in traitItems {
            let k = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                traitsDict[k] = v
            }
        }
        let next = StoryCharacterProfile(
            identity: identity.trimmingCharacters(in: .whitespacesAndNewlines),
            personality: personality.trimmingCharacters(in: .whitespacesAndNewlines),
            background: background.trimmingCharacters(in: .whitespacesAndNewlines),
            entryHook: entryHook.trimmingCharacters(in: .whitespacesAndNewlines),
            worldGenre: worldGenre.trimmingCharacters(in: .whitespacesAndNewlines),
            traits: traitsDict,
            qaRecords: session.profile?.qaRecords ?? [],
            tavernCard: session.profile?.tavernCard
        )
        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await onSave(next)
                StoryHaptics.success()
                dismiss()
            } catch {
                errorMessage = "保存角色档案失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - 2. Character Visual Consistency Manager (生图角色形象库)

@MainActor
struct StoryCharacterVisualManagerSheet: View {
    let sessionID: UUID
    let protagonistName: String?
    let appearance: LibraryAppearance
    var seedPrompt: String? = nil
    var defaultWorldGenre: StoryWorldGenre = .general

    @Environment(\.dismiss) private var dismiss
    @State private var worldProfile: StoryWorldVisualProfile = StoryWorldVisualProfile()
    @State private var sheets: [StoryCharacterVisualSheet] = []
    @State private var editingSheet: StoryCharacterVisualSheet?
    @State private var isCreatingNew = false

    private var effectiveWorldGenre: StoryWorldGenre {
        StoryWorldVisualStore.effectiveGenre(sessionGenre: defaultWorldGenre, profile: worldProfile)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    worldAnchorCard

                    Text("角色形象采用“核心容貌锁定 + 服饰/武器随剧情变化”机制：跨幕保持主角与配角可辨认，但剧情换装、战损、换武器或日常无械时自动让位，不再僵硬套用旧衣旧剑。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            isCreatingNew = true
                        } label: {
                            Label("新增角色形象", systemImage: "person.badge.plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(appearance.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.visuals.add")

                        if let protagonistName, !protagonistName.isEmpty,
                           !sheets.contains(where: { $0.isProtagonist }) {
                            Button {
                                editingSheet = StoryCharacterVisualSheet(
                                    name: protagonistName,
                                    isProtagonist: true,
                                    appearanceTokens: seedPrompt ?? ""
                                )
                            } label: {
                                Label("登记主角「\(protagonistName)」", systemImage: "sparkles")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(appearance.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if sheets.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "person.2.crop.square.stack")
                                .font(.title2)
                                .foregroundStyle(appearance.secondary.opacity(0.7))
                            Text("暂未登记角色视觉形象")
                                .font(.subheadline.weight(.semibold))
                            Text("可随时登记主角和配角的发色、服饰、武器等特征，生图时将自动保持形象统一。")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(28)
                        .frame(maxWidth: .infinity)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        ForEach(sheets) { sheet in
                            visualSheetRow(sheet)
                        }
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("生图世界观与角色形象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.visuals.close")
                }
            }
        }
        .onAppear {
            reload()
        }
        .sheet(isPresented: $isCreatingNew) {
            StoryCharacterVisualEditorSheet(
                initial: StoryCharacterVisualSheet(
                    name: "",
                    isProtagonist: sheets.isEmpty,
                    appearanceTokens: seedPrompt ?? ""
                ),
                appearance: appearance
            ) { saved in
                StoryCharacterVisualStore.upsert(saved, sessionID: sessionID)
                reload()
            }
        }
        .sheet(item: $editingSheet) { target in
            StoryCharacterVisualEditorSheet(initial: target, appearance: appearance) { saved in
                StoryCharacterVisualStore.upsert(saved, sessionID: sessionID)
                reload()
            }
        }
        .accessibilityIdentifier("story.visuals.sheet")
    }

    private func visualSheetRow(_ sheet: StoryCharacterVisualSheet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(sheet.name)
                    .font(.subheadline.weight(.semibold))
                if sheet.isProtagonist {
                    Text("主角")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.accentSoft, in: Capsule())
                }
                if !sheet.aliases.isEmpty {
                    Text(sheet.aliases.joined(separator: " / "))
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { sheet.locked },
                    set: { next in
                        var updated = sheet
                        updated.locked = next
                        StoryCharacterVisualStore.upsert(updated, sessionID: sessionID)
                        reload()
                    }
                ))
                .labelsHidden()
                .tint(appearance.accent)
            }

            if !sheet.appearanceTokens.isEmpty {
                detailLine("辨识核", sheet.appearanceTokens)
            }
            if !sheet.outfitTokens.isEmpty {
                detailLine("常驻服饰", sheet.outfitTokens)
            }
            if !sheet.weaponAndPropsTokens.isEmpty {
                detailLine("常用武器", sheet.weaponAndPropsTokens)
            }
            HStack(spacing: 6) {
                strategyBadge(sheet.allowSceneOutfitOverride ? "换装随剧情" : "服饰固定")
                strategyBadge("武器：\(sheet.weaponCarryMode.displayTitle)")
            }
            if !sheet.lastChangeNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("近期演变：\(sheet.lastChangeNote)")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("编辑") {
                    editingSheet = sheet
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .buttonStyle(.plain)

                Button("删除") {
                    StoryCharacterVisualStore.delete(id: sheet.id, sessionID: sessionID)
                    reload()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.sealAccent)
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(sheet.locked ? appearance.accent.opacity(0.45) : appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var worldAnchorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "globe.asia.australia")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("世界观生图锚点")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(effectiveWorldGenre.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appearance.accentSoft, in: Capsule())
            }

            Toggle(isOn: Binding(
                get: { worldProfile.enabled },
                set: { next in
                    worldProfile.enabled = next
                    StoryWorldVisualStore.save(worldProfile, sessionID: sessionID)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动绑定世界观人物与环境特征")
                        .font(.caption.weight(.medium))
                    Text("确保中式修仙、武侠、现代等题材符合原著文化与建筑风貌，避免生图模型偏移成西幻或异域人种。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.visuals.worldAnchorToggle")

            if worldProfile.enabled {
                HStack(spacing: 8) {
                    Text("世界观题材")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    Spacer()
                    Picker("世界观题材", selection: Binding<String>(
                        get: { worldProfile.genreOverride?.rawValue ?? "__auto__" },
                        set: { value in
                            worldProfile.genreOverride = (value == "__auto__") ? nil : StoryWorldGenre(rawValue: value)
                            StoryWorldVisualStore.save(worldProfile, sessionID: sessionID)
                        }
                    )) {
                        Text("自动识别（\(defaultWorldGenre.rawValue)）").tag("__auto__")
                        ForEach(StoryWorldGenre.allCases, id: \.rawValue) { genre in
                            Text(genre.rawValue).tag(genre.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(appearance.accent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("补充本局世界观视觉词（可选，如朝代、地域、宗门建筑风格）")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                    TextField("", text: Binding(
                        get: { worldProfile.customWorldTokens },
                        set: { next in
                            worldProfile.customWorldTokens = next
                            StoryWorldVisualStore.save(worldProfile, sessionID: sessionID)
                        }
                    ))
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityIdentifier("story.visuals.worldCustomTokens")
                }
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(worldProfile.enabled ? appearance.accent.opacity(0.4) : appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func strategyBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(appearance.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(appearance.subtleSurface, in: Capsule())
    }

    private func detailLine(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .frame(width: 56, alignment: .leading)
            Text(text)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reload() {
        worldProfile = StoryWorldVisualStore.load(sessionID: sessionID)
        sheets = StoryCharacterVisualStore.load(sessionID: sessionID)
    }
}

@MainActor
private struct StoryCharacterVisualEditorSheet: View {
    let initial: StoryCharacterVisualSheet
    let appearance: LibraryAppearance
    let onSave: (StoryCharacterVisualSheet) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var aliasesText: String
    @State private var isProtagonist: Bool
    @State private var appearanceTokens: String
    @State private var outfitTokens: String
    @State private var weaponTokens: String
    @State private var allowSceneOutfitOverride: Bool
    @State private var weaponCarryMode: StoryCharacterVisualSheet.WeaponCarryMode
    @State private var lastChangeNote: String
    @State private var locked: Bool

    init(
        initial: StoryCharacterVisualSheet,
        appearance: LibraryAppearance,
        onSave: @escaping (StoryCharacterVisualSheet) -> Void
    ) {
        self.initial = initial
        self.appearance = appearance
        self.onSave = onSave
        _name = State(initialValue: initial.name)
        _aliasesText = State(initialValue: initial.aliases.joined(separator: ", "))
        _isProtagonist = State(initialValue: initial.isProtagonist)
        _appearanceTokens = State(initialValue: initial.appearanceTokens)
        _outfitTokens = State(initialValue: initial.outfitTokens)
        _weaponTokens = State(initialValue: initial.weaponAndPropsTokens)
        _allowSceneOutfitOverride = State(initialValue: initial.allowSceneOutfitOverride)
        _weaponCarryMode = State(initialValue: initial.weaponCarryMode)
        _lastChangeNote = State(initialValue: initial.lastChangeNote)
        _locked = State(initialValue: initial.locked)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    editorField("角色名", text: $name, multiline: false)
                    editorField("别名 / 英文名（逗号分隔，用于匹配 [img: ...]）", text: $aliasesText, multiline: false)
                    Toggle("标记为主角", isOn: $isProtagonist).tint(appearance.accent)
                    Toggle("启用该角色形象管理", isOn: $locked).tint(appearance.accent)
                    editorField("不变辨识核：面部特征、族群、发色、瞳色与标志印记（跨幕锁定）", text: $appearanceTokens, multiline: true)
                    editorField("当前常驻服饰与配色", text: $outfitTokens, multiline: true)
                    Toggle(isOn: $allowSceneOutfitOverride) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("剧情换装/战损时自动让位（推荐）")
                                .font(.caption.weight(.medium))
                            Text("当画面描述已写换穿夜行衣、礼服、战损或乔装时，保留辨识核但不再硬塞旧常驻服饰。")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    .tint(appearance.accent)
                    editorField("当前常用武器、法宝与随身配饰", text: $weaponTokens, multiline: true)
                    HStack(spacing: 8) {
                        Text("武器/配饰携带策略")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer()
                        Picker("武器携带策略", selection: $weaponCarryMode) {
                            ForEach(StoryCharacterVisualSheet.WeaponCarryMode.allCases, id: \.self) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(appearance.accent)
                    }
                    editorField("近期剧情外观演变备注（可选，阶段摘要也会自动记录）", text: $lastChangeNote, multiline: false)
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .navigationTitle(initial.name.isEmpty ? "新增角色形象" : "编辑角色形象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        let aliases = aliasesText
                            .replacingOccurrences(of: "，", with: ",")
                            .components(separatedBy: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        let result = StoryCharacterVisualSheet(
                            id: initial.id,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            aliases: aliases,
                            isProtagonist: isProtagonist,
                            appearanceTokens: appearanceTokens.trimmingCharacters(in: .whitespacesAndNewlines),
                            outfitTokens: outfitTokens.trimmingCharacters(in: .whitespacesAndNewlines),
                            weaponAndPropsTokens: weaponTokens.trimmingCharacters(in: .whitespacesAndNewlines),
                            allowSceneOutfitOverride: allowSceneOutfitOverride,
                            weaponCarryMode: weaponCarryMode,
                            lastChangeNote: lastChangeNote.trimmingCharacters(in: .whitespacesAndNewlines),
                            locked: locked
                        )
                        onSave(result)
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func editorField(_ title: String, text: Binding<String>, multiline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
            if multiline {
                TextField("", text: text, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(2...5)
                    .padding(10)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                TextField("", text: text)
                    .font(.subheadline)
                    .padding(10)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}

// MARK: - 3. Quick Action Templates & Favorites Sheet (快捷行动模板与常用指令收藏)

@MainActor
struct StoryActionTemplatesSheet: View {
    let currentDraft: String
    let appearance: LibraryAppearance
    let onInsert: (String, StoryActionTemplate.InsertMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var favorites: [StoryActionTemplate] = []
    @State private var insertMode: StoryActionTemplate.InsertMode = .append
    @State private var newFavTitle: String = ""
    @State private var newFavText: String = ""
    @State private var isAddingFavorite = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("插入方式", selection: $insertMode) {
                        Text("追加到草稿末尾").tag(StoryActionTemplate.InsertMode.append)
                        Text("替换当前草稿").tag(StoryActionTemplate.InsertMode.replace)
                    }
                    .pickerStyle(.segmented)

                    if !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let autoTitle = String(trimmed.prefix(10))
                            newFavTitle = autoTitle
                            newFavText = trimmed
                            isAddingFavorite = true
                        } label: {
                            Label("将当前输入框内容存为常用收藏", systemImage: "star.badge.plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.templates.saveCurrentDraft")
                    }

                    if isAddingFavorite {
                        addFavoriteCard
                    }

                    favoritesSection

                    ForEach([StoryActionTemplate.Category.action, .pacing, .perspective], id: \.self) { category in
                        let items = StoryActionTemplate.builtInTemplates.filter { $0.category == category }
                        if !items.isEmpty {
                            templateCategorySection(title: category.displayTitle, items: items, deletable: false)
                        }
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("快捷行动模板与收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        newFavTitle = ""
                        newFavText = ""
                        isAddingFavorite.toggle()
                    } label: {
                        Image(systemName: isAddingFavorite ? "xmark" : "plus")
                            .foregroundStyle(appearance.accent)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
        }
        .onAppear {
            favorites = StoryActionTemplateStore.favorites()
        }
        .accessibilityIdentifier("story.templates.sheet")
    }

    private var addFavoriteCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("新建常用指令收藏")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
            Text("短标题").font(.caption2).foregroundStyle(appearance.secondary)
            TextField("", text: $newFavTitle)
                .font(.caption)
                .padding(9)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text("指令内容").font(.caption2).foregroundStyle(appearance.secondary)
            TextField("", text: $newFavText, axis: .vertical)
                .font(.caption)
                .lineLimit(2...4)
                .padding(9)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Button("保存收藏") {
                let tpl = StoryActionTemplate(title: newFavTitle, text: newFavText, category: .favorite, isBuiltIn: false)
                favorites = StoryActionTemplateStore.saveFavorite(tpl)
                newFavTitle = ""
                newFavText = ""
                isAddingFavorite = false
                StoryHaptics.success()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(appearance.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(appearance.accentSoft, in: Capsule())
            .buttonStyle(.plain)
            .disabled(
                newFavTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || newFavText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
        .padding(12)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var favoritesSection: some View {
        if !favorites.isEmpty {
            templateCategorySection(title: "我的常用收藏", items: favorites, deletable: true)
        }
    }

    private func templateCategorySection(title: String, items: [StoryActionTemplate], deletable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)

            ForEach(items) { item in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        StoryHaptics.selection()
                        onInsert(item.text, insertMode)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text(item.text)
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)

                    if deletable {
                        Button {
                            StoryActionTemplateStore.deleteFavorite(id: item.id)
                            favorites = StoryActionTemplateStore.favorites()
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

// MARK: - 4. Stage Summary & Continuity Ledger Section (Embedded inside StoryMemoryRepairSheet)

@MainActor
struct StoryContinuityAndSummarySection: View {
    let sessionID: UUID
    let latestStageSummary: String?
    let hasModelConfig: Bool
    let isRunningStageSummary: Bool
    let isOtherBusy: Bool
    let appearance: LibraryAppearance
    let onRunStageSummary: () -> Void

    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var autoSummaryEnabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var autoSummaryInterval = StoryRecurringAnalysisSettings.defaultInterval
    @State private var facts: [StoryContinuityFact] = []
    @State private var isAddingFact = false
    @State private var newKind: StoryContinuityFact.Kind = .characterBelief
    @State private var newSubject: String = ""
    @State private var newDetail: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            stageSummaryCard
            continuityLedgerCard
        }
        .onAppear {
            facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
        }
        .onChange(of: isRunningStageSummary) { running in
            if !running {
                facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
            }
        }
        .onChange(of: latestStageSummary) { _ in
            facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
        }
    }

    private var stageSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("自动阶段摘要", systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Button {
                    onRunStageSummary()
                } label: {
                    HStack(spacing: 4) {
                        if isRunningStageSummary {
                            ProgressView().tint(appearance.accent).scaleEffect(0.75)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(isRunningStageSummary ? "整理中…" : "立即整理摘要")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!hasModelConfig || isRunningStageSummary || isOtherBusy)
                .accessibilityIdentifier("story.memory.runStageSummary")
            }

            Toggle(isOn: $autoSummaryEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动定期阶段摘要与认知提炼")
                        .font(.caption.weight(.medium))
                    Text("每 \(StoryRecurringAnalysisSettings.normalizedInterval(autoSummaryInterval)) 幕自动总结剧情并同步防吃书账本（优先使用摘要模型档）")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }
            .tint(appearance.accent)

            if autoSummaryEnabled {
                HStack(spacing: 8) {
                    Text("触发间隔")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                    ForEach(StoryRecurringAnalysisSettings.intervalOptions, id: \.self) { opt in
                        let selected = StoryRecurringAnalysisSettings.normalizedInterval(autoSummaryInterval) == opt
                        Button("每 \(opt) 幕") {
                            autoSummaryInterval = opt
                            StoryHaptics.selection()
                        }
                        .font(.caption2.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(selected ? appearance.accentSoft : appearance.subtleSurface, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
            }

            if let latestStageSummary, !latestStageSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(latestStageSummary)
                    .font(.caption)
                    .foregroundStyle(appearance.foreground.opacity(0.9))
                    .lineSpacing(4)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text("本局暂无阶段摘要。可点击右上角「立即整理摘要」或开启自动定期整理。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var continuityLedgerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("已确立事实与角色认知（防吃书）", systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Button {
                    isAddingFact.toggle()
                } label: {
                    Label(isAddingFact ? "收起" : "记一条", systemImage: isAddingFact ? "chevron.up" : "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.continuity.addToggle")
            }

            Text("续写时将作为高优先级红线注入，防止前期已确立的因果与角色已知/猜到的真相在后文被推翻。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isAddingFact {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("类型", selection: $newKind) {
                        ForEach(StoryContinuityFact.Kind.allCases, id: \.self) { kind in
                            Text(kind.displayTitle).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)

                    Text("对象（角色名或事件）").font(.caption2).foregroundStyle(appearance.secondary)
                    TextField("", text: $newSubject)
                        .font(.caption)
                        .padding(8)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Text("已确立事实 / 角色已知或猜到的真相").font(.caption2).foregroundStyle(appearance.secondary)
                    TextField("", text: $newDetail, axis: .vertical)
                        .font(.caption)
                        .lineLimit(2...4)
                        .padding(8)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button("保存至防吃书红线") {
                        let item = StoryContinuityFact(kind: newKind, subject: newSubject, detail: newDetail, locked: true)
                        facts = StoryContinuityLedgerStore.upsert(item, sessionID: sessionID)
                        newSubject = ""
                        newDetail = ""
                        isAddingFact = false
                        StoryHaptics.success()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(appearance.accentSoft, in: Capsule())
                    .buttonStyle(.plain)
                    .disabled(
                        newSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || newDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
                .padding(10)
                .background(appearance.page.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if facts.isEmpty {
                Text("暂无手动或自动记录。整理阶段摘要时会自动提炼，也可点击右上角「记一条」手动锁定关键真相。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            } else {
                ForEach(facts) { item in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.kind.displayTitle)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(appearance.accentSoft, in: Capsule())
                                Text(item.subject)
                                    .font(.caption.weight(.semibold))
                                if let seq = item.turnSequence {
                                    Text("第\(seq)幕")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                }
                            }
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Button {
                            StoryContinuityLedgerStore.delete(id: item.id, sessionID: sessionID)
                            facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption2)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}
