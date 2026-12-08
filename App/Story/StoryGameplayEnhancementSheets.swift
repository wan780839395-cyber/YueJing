import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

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
    var embedded: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var worldProfile: StoryWorldVisualProfile = StoryWorldVisualProfile()
    @State private var sheets: [StoryCharacterVisualSheet] = []
    @State private var editingSheet: StoryCharacterVisualSheet?
    @State private var isCreatingNew = false
    @State private var generatingPortraitSheetID: UUID?
    @State private var portraitErrorMessage: String?
    private var effectiveWorldGenre: StoryWorldGenre {
        StoryWorldVisualStore.effectiveGenre(sessionGenre: defaultWorldGenre, profile: worldProfile)
    }

    var body: some View {
        Group {
            if embedded {
                visualManagerContent
            } else {
                NavigationStack {
                    ScrollView {
                        visualManagerContent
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

    private var visualManagerContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            worldAnchorCard

                    if let portraitErrorMessage {
                        Text(portraitErrorMessage)
                            .font(.caption)
                            .foregroundStyle(appearance.sealAccent)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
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
                if !sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(sheet.roleTag)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.subtleSurface, in: Capsule())
                }
                Text("好感：\(sheet.favorabilityTier.displayTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(appearance.accentSoft, in: Capsule())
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

            HStack(alignment: .top, spacing: 12) {
                if let path = sheet.referenceImagePath,
                   !path.isEmpty,
                   let uiImage = UIImage(contentsOfFile: path) {
                    VStack(spacing: 4) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                            }
                        Text("定妆照")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    if !sheet.appearanceTokens.isEmpty {
                        detailLine("辨识核", sheet.appearanceTokens)
                    }
                    if !sheet.outfitTokens.isEmpty {
                        detailLine("常驻服饰", sheet.outfitTokens)
                    }
                    if !sheet.weaponAndPropsTokens.isEmpty {
                        detailLine("常用武器", sheet.weaponAndPropsTokens)
                    }
                    if !sheet.favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detailLine("好感印象", sheet.favorabilityImpression)
                    }
                    if !sheet.favorabilityReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detailLine("演变缘由", sheet.favorabilityReason)
                    }
                    if !sheet.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detailLine("人物备注", sheet.notes)
                    }
                }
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
                let hasPortrait = (sheet.referenceImagePath?.isEmpty == false)
                let isGenerating = generatingPortraitSheetID == sheet.id
                Button {
                    generatePortrait(for: sheet)
                } label: {
                    HStack(spacing: 4) {
                        if isGenerating {
                            ProgressView()
                                .tint(appearance.accent)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "person.crop.rectangle.stack")
                        }
                        Text(isGenerating ? "生成中…" : (hasPortrait ? "重生成定妆照" : "生成定妆照"))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(generatingPortraitSheetID != nil)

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

    private func generatePortrait(for sheet: StoryCharacterVisualSheet) {
        portraitErrorMessage = nil
        guard let config = try? StoryImageModelVault.load() else {
            portraitErrorMessage = "请先配置生图模型后再生成角色定妆照。"
            return
        }
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("StoryCharacterPortraits", isDirectory: true)
        let stylePrompt = worldProfile.enabled
            ? [effectiveWorldGenre.imageWorldAnchorTokens, worldProfile.customWorldTokens]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            : ""
        let turnIndex = max(sheet.effectiveTurnIndex, StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID).effectiveTurnIndex)
        generatingPortraitSheetID = sheet.id
        Task { @MainActor in
            defer { generatingPortraitSheetID = nil }
            do {
                _ = try await StoryImageGenerator.generateCharacterPortrait(
                    for: sheet,
                    stylePrompt: stylePrompt,
                    configuration: config,
                    sessionID: sessionID,
                    effectiveTurnIndex: turnIndex,
                    directory: directory
                )
                reload()
                StoryHaptics.success()
            } catch {
                portraitErrorMessage = "生成定妆照失败：\(error.localizedDescription)"
            }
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
    @State private var roleTag: String
    @State private var favorabilityTier: StoryFavorabilityTier
    @State private var favorabilityImpression: String
    @State private var favorabilityReason: String
    @State private var notes: String
    @State private var referenceImagePath: String?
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
        _roleTag = State(initialValue: initial.roleTag)
        _favorabilityTier = State(initialValue: initial.favorabilityTier)
        _favorabilityImpression = State(initialValue: initial.favorabilityImpression)
        _favorabilityReason = State(initialValue: initial.favorabilityReason)
        _notes = State(initialValue: initial.notes)
        _referenceImagePath = State(initialValue: initial.referenceImagePath)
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
                    editorField("身份定位 / 角色标签（如：同门师姐、宿敌、神秘掌柜）", text: $roleTag, multiline: false)
                    Toggle("标记为主角", isOn: $isProtagonist).tint(appearance.accent)
                    Toggle("启用该角色形象管理", isOn: $locked).tint(appearance.accent)

                    HStack(spacing: 8) {
                        Text("当前好感度层级")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer()
                        Picker("好感度层级", selection: $favorabilityTier) {
                            ForEach(StoryFavorabilityTier.allCases, id: \.self) { tier in
                                Text("\(tier.displayTitle)（\(tier.promptDescription)）").tag(tier)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(appearance.accent)
                    }
                    editorField("对主角的主观好感印象", text: $favorabilityImpression, multiline: true)
                    editorField("好感度变化缘由", text: $favorabilityReason, multiline: true)
                    editorField("人物补充备注与性格记忆", text: $notes, multiline: true)

                    if let path = referenceImagePath, !path.isEmpty {
                        HStack(spacing: 10) {
                            if let uiImage = UIImage(contentsOfFile: path) {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已绑定定妆参考照")
                                    .font(.caption.weight(.semibold))
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("清除定妆照") {
                                referenceImagePath = nil
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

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
                            locked: locked,
                            referenceImagePath: referenceImagePath,
                            roleTag: roleTag.trimmingCharacters(in: .whitespacesAndNewlines),
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            favorabilityTier: favorabilityTier,
                            favorabilityImpression: favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines),
                            favorabilityReason: favorabilityReason.trimmingCharacters(in: .whitespacesAndNewlines),
                            favorabilityUpdatedAtTurn: initial.favorabilityUpdatedAtTurn,
                            effectiveTurnIndex: initial.effectiveTurnIndex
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
    @State private var stateAnchor: StoryStateAnchor = StoryStateAnchor()
    @State private var contradictions: [StoryContinuityContradiction] = []
    @State private var isEditingAnchor = false
    @State private var draftCurrentTime: String = ""
    @State private var draftCurrentLocation: String = ""
    @State private var draftNewCharacter: String = ""
    @State private var draftNewItem: String = ""
    @State private var isAddingFact = false
    @State private var newKind: StoryContinuityFact.Kind = .characterBelief
    @State private var newSubject: String = ""
    @State private var newDetail: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            stageSummaryCard
            stateAnchorCard
            continuityLedgerCard
        }
        .onAppear {
            reloadContinuityState()
        }
        .onChange(of: isRunningStageSummary) { running in
            if !running {
                reloadContinuityState()
            }
        }
        .onChange(of: latestStageSummary) { _ in
            reloadContinuityState()
        }
    }

    private func reloadContinuityState() {
        facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
        stateAnchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID)
        contradictions = StoryContinuityLedgerStore.lastContradictions(sessionID: sessionID)
        draftCurrentTime = stateAnchor.currentTime
        draftCurrentLocation = stateAnchor.currentLocation
    }

    private var stateAnchorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("当前场景与随身状态锚点（State Anchor）", systemImage: "location.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Button {
                    if isEditingAnchor {
                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                            sessionID: sessionID,
                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                            currentTime: draftCurrentTime.trimmingCharacters(in: .whitespacesAndNewlines),
                            currentLocation: draftCurrentLocation.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        StoryHaptics.success()
                    } else {
                        draftCurrentTime = stateAnchor.currentTime
                        draftCurrentLocation = stateAnchor.currentLocation
                    }
                    isEditingAnchor.toggle()
                } label: {
                    Text(isEditingAnchor ? "保存时间/地点" : "编辑时间/地点")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                }
                .buttonStyle(.plain)
            }

            if isEditingAnchor {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("当前时间")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 56, alignment: .leading)
                        TextField("如：子时、第三日清晨", text: $draftCurrentTime)
                            .font(.caption)
                            .padding(7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onSubmit {
                                stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                    sessionID: sessionID,
                                    effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                    currentTime: draftCurrentTime.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                            }
                    }
                    HStack(spacing: 8) {
                        Text("当前地点")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 56, alignment: .leading)
                        TextField("如：青云门后山竹林", text: $draftCurrentLocation)
                            .font(.caption)
                            .padding(7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onSubmit {
                                stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                    sessionID: sessionID,
                                    effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                    currentLocation: draftCurrentLocation.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                            }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Label(stateAnchor.currentTime.isEmpty ? "时间未定" : stateAnchor.currentTime, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(stateAnchor.currentTime.isEmpty ? appearance.secondary : appearance.foreground)
                    Label(stateAnchor.currentLocation.isEmpty ? "地点未定" : stateAnchor.currentLocation, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(stateAnchor.currentLocation.isEmpty ? appearance.secondary : appearance.foreground)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("在场人物")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                if stateAnchor.presentCharacters.isEmpty {
                    Text("暂无记录在场人物")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(stateAnchor.presentCharacters, id: \.self) { character in
                                HStack(spacing: 4) {
                                    Text(character)
                                        .font(.caption2.weight(.medium))
                                    Button {
                                        let updated = stateAnchor.presentCharacters.filter { $0 != character }
                                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                            sessionID: sessionID,
                                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                            presentCharacters: updated
                                        )
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(appearance.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(appearance.subtleSurface, in: Capsule())
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("添加在场人物…", text: $draftNewCharacter)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("添加") {
                        let trimmed = draftNewCharacter.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        var updated = stateAnchor.presentCharacters
                        if !updated.contains(trimmed) {
                            updated.append(trimmed)
                        }
                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                            sessionID: sessionID,
                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                            presentCharacters: updated
                        )
                        draftNewCharacter = ""
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                    .disabled(draftNewCharacter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("随身关键物品（点击一键移除已消耗/丢失物品）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                if stateAnchor.keyItems.isEmpty {
                    Text("暂无随身关键物品")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(stateAnchor.keyItems, id: \.self) { item in
                                HStack(spacing: 4) {
                                    Text(item)
                                        .font(.caption2.weight(.medium))
                                    Button {
                                        let updated = stateAnchor.keyItems.filter { $0 != item }
                                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                            sessionID: sessionID,
                                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                            keyItems: updated
                                        )
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(appearance.sealAccent)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(appearance.accentSoft, in: Capsule())
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("添加随身关键物品…", text: $draftNewItem)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("添加") {
                        let trimmed = draftNewItem.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        var updated = stateAnchor.keyItems
                        if !updated.contains(trimmed) {
                            updated.append(trimmed)
                        }
                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                            sessionID: sessionID,
                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                            keyItems: updated
                        )
                        draftNewItem = ""
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                    .disabled(draftNewItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !contradictions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("已拦截设定冲突诊断（\(contradictions.count)）", systemImage: "exclamationmark.shield.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.sealAccent)
                    ForEach(Array(contradictions.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("[\(item.kind.displayTitle)] \(item.subject) · 第\(item.turnIndex)幕")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text("已锁定事实：\(item.existingFact.detail)")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                            Text("拦截冲突项：\(item.rejectedCandidate.detail)（\(item.reason)）")
                                .font(.caption2)
                                .foregroundStyle(appearance.sealAccent)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.sealSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.top, 4)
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

// MARK: - 4. SillyTavern + LittleWhiteBox Generic Preset Scheduled Tasks & <<taskjs>> WebView Host

extension LibraryService {
    func storyPresetVersion(id: String) async throws -> StoryPresetVersion {
        try await store.storyPreset(id: id)
    }

    func storyTavernVariables(sessionID: UUID) async throws -> [String: String] {
        try await exportStoryVariables(sessionID: sessionID).values
    }

    func runStoryPresetScheduledTask(
        sessionID: UUID,
        taskID: String,
        presetID: String? = nil,
        transport: StoryModelTransport? = nil
    ) async throws -> [String: String] {
        try await runStoryPresetScheduledTask(
            sessionID: sessionID,
            taskID: taskID,
            fallbackPresetID: presetID,
            transport: transport
        )
    }
}

@MainActor
struct StoryPresetScheduledTasksSheet: View {
    let sessionID: UUID
    let presetID: String?
    let service: LibraryService?
    let appearance: LibraryAppearance
    var embedded: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var version: StoryPresetVersion?
    @State private var variables: [String: String] = [:]
    @State private var isLoading = false
    @State private var runningTaskID: String?
    @State private var savingTaskID: String?
    @State private var statusMessage: String?
    @State private var activeScriptTask: StoryPresetScheduledTask?

    private var resolvedPresetID: String? {
        if let trimmed = presetID?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        let global = UserDefaults.standard.string(forKey: "story.globalPresetID")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return global.isEmpty ? nil : global
    }

    var body: some View {
        Group {
            if embedded {
                tasksScrollContent
            } else {
                NavigationStack {
                    tasksScrollContent
                        .navigationTitle("预设周期任务与脚本")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { dismiss() }
                                    .foregroundStyle(appearance.secondary)
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button {
                                    Task { await loadPresetAndVariables() }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .foregroundStyle(appearance.accent)
                                .disabled(isLoading || runningTaskID != nil)
                            }
                        }
                }
            }
        }
        .task {
            await loadPresetAndVariables()
        }
        .sheet(item: $activeScriptTask) { scriptTask in
            if let currentVersion = version {
                StoryTaskJSWebViewSheet(
                    sessionID: sessionID,
                    task: scriptTask,
                    version: currentVersion,
                    variables: variables,
                    service: service,
                    appearance: appearance,
                    onVersionUpdated: { updated in
                        version = updated
                        if let refreshed = updated.scheduledTasks.first(where: { $0.id == scriptTask.id }) {
                            activeScriptTask = refreshed
                        }
                    },
                    onVariablesUpdated: { updatedVars in
                        variables = updatedVars
                    }
                )
            }
        }
    }

    private var tasksScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                    headerBanner
                    if let statusMessage, !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(appearance.accent)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if isLoading && version == nil {
                        HStack(spacing: 8) {
                            ProgressView().tint(appearance.accent)
                            Text("正在读取当前预设与分支变量…")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                        }
                        .padding(16)
                    } else if let currentVersion = version {
                        if currentVersion.scheduledTasks.isEmpty {
                            emptyTasksCard(presetName: currentVersion.summary.name)
                        } else {
                            ForEach(currentVersion.scheduledTasks) { task in
                                taskCard(for: task, in: currentVersion)
                            }
                        }
                    } else {
                        noPresetCard
                    }
                }
                .padding(16)
        }
        .background(appearance.page.ignoresSafeArea())
    }

    private var headerBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles.tv")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Text(version.map { "当前预设：\($0.summary.name)" } ?? "未选择活跃预设")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                if let count = version?.scheduledTasks.count, count > 0 {
                    Text("\(count) 项任务")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: Capsule())
                }
            }
            Text("动态解析当前导入预设内的 scheduledTasks、关联条目开关与 <<taskjs>> 交互脚本面板；所有修改自动持久化至预设快照与当前分支变量。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var noPresetCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("未绑定预设", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text("请先在剧场顶部切换或导入包含周期任务的 SillyTavern / LittleWhiteBox 预设。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func emptyTasksCard(presetName: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("「\(presetName)」无周期任务", systemImage: "tray")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text("当前预设未定义 scheduledTasks 任务列表。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func taskCard(for task: StoryPresetScheduledTask, in currentVersion: StoryPresetVersion) -> some View {
        let hasTaskJS = task.buttonActivated || (task.commands.contains("<<taskjs>>") && task.scaffold.isEmpty)
        let relatedEntryIndices = currentVersion.entries.indices.filter { idx in
            currentVersion.entries[idx].content.contains("\(task.name).")
        }
        let taskVarKeys = variables.keys.filter { $0.hasPrefix("\(task.name).") }.sorted()
        let isRunning = runningTaskID == task.id

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        if task.buttonActivated {
                            Text("按钮脚本")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(appearance.accentSoft, in: Capsule())
                        }
                        if !task.scaffold.isEmpty {
                            Text("轨迹提示词 \(task.scaffold.count) 条")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    Text("时机：\(task.triggerTiming) · 楼层：\(task.floorType)")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 4)
                Toggle(
                    "自动运行",
                    isOn: Binding(
                        get: { task.autoEnabled && !task.disabled },
                        set: { enabled in
                            var updated = task
                            updated.autoEnabled = enabled
                            updated.disabled = !enabled
                            Task { await saveTask(updated) }
                        }
                    )
                )
                .labelsHidden()
                .tint(appearance.accent)
            }

            if hasTaskJS {
                Button {
                    activeScriptTask = task
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal.fill")
                            .font(.caption.weight(.semibold))
                        Text("打开脚本面板 (WebView 宿主兼容)")
                            .font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 8) {
                Stepper(
                    value: Binding(
                        get: { max(0, task.interval) },
                        set: { newVal in
                            var updated = task
                            updated.interval = max(0, newVal)
                            Task { await saveTask(updated) }
                        }
                    ),
                    in: 0...100
                ) {
                    HStack {
                        Text("自动间隔")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer()
                        Text(task.interval <= 0 ? "0（仅手动）" : "每 \(task.interval) 幕自动运行")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(appearance.accent)
                    }
                }

                Stepper(
                    value: Binding(
                        get: { max(1, task.historyDepth ?? 5) },
                        set: { newVal in
                            var updated = task
                            updated.historyDepth = max(1, newVal)
                            Task { await saveTask(updated) }
                        }
                    ),
                    in: 1...100
                ) {
                    HStack {
                        Text("历史幕数 (historyDepth)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer()
                        Text("\(max(1, task.historyDepth ?? 5)) 幕")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("自定义偏好 (<user_preference>)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer()
                        Toggle(
                            "启用偏好",
                            isOn: Binding(
                                get: { task.userPrefEnabled },
                                set: { enabled in
                                    var updated = task
                                    updated.userPrefEnabled = enabled
                                    Task { await saveTask(updated) }
                                }
                            )
                        )
                        .labelsHidden()
                        .scaleEffect(0.8)
                        .tint(appearance.accent)
                    }
                    TextField(
                        "输入附加偏好要求（保存后自动注入任务上下文）…",
                        text: Binding(
                            get: { task.userPrefText },
                            set: { newText in
                                updateLocalTask(task.id) {
                                    $0.userPrefText = newText
                                    if !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        $0.userPrefEnabled = true
                                    }
                                }
                            }
                        ),
                        axis: .vertical
                    )
                    .font(.caption)
                    .lineLimit(1...4)
                    .padding(8)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onSubmit {
                        if let latest = version?.scheduledTasks.first(where: { $0.id == task.id }) {
                            Task { await saveTask(latest) }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("保存偏好文本") {
                            if let latest = version?.scheduledTasks.first(where: { $0.id == task.id }) {
                                Task { await saveTask(latest) }
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(10)
            .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if !task.scaffold.isEmpty {
                Button {
                    Task { await runTaskNow(task, presetID: currentVersion.summary.id) }
                } label: {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView().tint(Color.white).scaleEffect(0.8)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.caption.weight(.semibold))
                        }
                        Text(isRunning ? "正在运行任务…" : "立即运行任务")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(appearance.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(runningTaskID != nil)
            }

            if !relatedEntryIndices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("关联预设条目快捷开关（\(relatedEntryIndices.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                    ForEach(relatedEntryIndices, id: \.self) { entryIdx in
                        let entry = currentVersion.entries[entryIdx]
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name.isEmpty ? entry.identifier : entry.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appearance.foreground)
                                Text("role: \(entry.role) · depth: \(entry.injectionDepth)")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                            }
                            Spacer(minLength: 4)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { entry.enabled },
                                    set: { newEnabled in
                                        Task { await toggleRelatedEntry(at: entryIdx, enabled: newEnabled) }
                                    }
                                )
                            )
                            .labelsHidden()
                            .tint(appearance.accent)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if !taskVarKeys.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已提取变量预览（\(taskVarKeys.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                    ForEach(taskVarKeys, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key)
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(appearance.accent)
                            Text(variables[key] ?? "")
                                .font(.caption2)
                                .foregroundStyle(appearance.foreground)
                                .lineLimit(4)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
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

    private func updateLocalTask(_ id: String, mutate: (inout StoryPresetScheduledTask) -> Void) {
        guard var current = version,
              let idx = current.scheduledTasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&current.scheduledTasks[idx])
        version = current
    }

    private func loadPresetAndVariables() async {
        guard let service else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if let pid = resolvedPresetID {
                version = try await service.storyPresetVersion(id: pid)
            } else {
                version = nil
            }
            variables = try await service.storyTavernVariables(sessionID: sessionID)
        } catch {
            statusMessage = "读取预设任务失败：\(error.localizedDescription)"
        }
    }

    private func saveTask(_ updatedTask: StoryPresetScheduledTask) async {
        guard let service, var current = version else { return }
        guard let idx = current.scheduledTasks.firstIndex(where: { $0.id == updatedTask.id }) else { return }
        current.scheduledTasks[idx] = updatedTask
        savingTaskID = updatedTask.id
        defer { savingTaskID = nil }
        do {
            let saved = try await service.updateStoryPresetVersion(current)
            version = saved
            statusMessage = "已保存「\(updatedTask.name)」任务设置。"
        } catch {
            statusMessage = "保存任务失败：\(error.localizedDescription)"
        }
    }

    private func toggleRelatedEntry(at index: Int, enabled: Bool) async {
        guard let service, var current = version, current.entries.indices.contains(index) else { return }
        let old = current.entries[index]
        current.entries[index] = StoryPresetEntry(
            identifier: old.identifier,
            name: old.name,
            role: old.role,
            enabled: enabled,
            content: old.content,
            isHistory: old.isHistory,
            injectionPosition: old.injectionPosition,
            injectionDepth: old.injectionDepth,
            injectionOrder: old.injectionOrder
        )
        do {
            let saved = try await service.updateStoryPresetVersion(current)
            version = saved
            statusMessage = "已\(enabled ? "开启" : "关闭")关联条目「\(old.name.isEmpty ? old.identifier : old.name)」。"
        } catch {
            statusMessage = "更新条目开关失败：\(error.localizedDescription)"
        }
    }

    private func runTaskNow(_ task: StoryPresetScheduledTask, presetID: String) async {
        guard let service else { return }
        runningTaskID = task.id
        defer { runningTaskID = nil }
        do {
            let extracted = try await service.runStoryPresetScheduledTask(
                sessionID: sessionID,
                taskID: task.id,
                presetID: presetID
            )
            variables = try await service.storyTavernVariables(sessionID: sessionID)
            statusMessage = extracted.isEmpty
                ? "已运行「\(task.name)」，本次未提取到新增标签变量。"
                : "已运行「\(task.name)」，更新 \(extracted.count) 项变量：\(extracted.keys.sorted().joined(separator: "、"))"
        } catch {
            statusMessage = "运行「\(task.name)」失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Unified Extensions & State Hub Sheet

@MainActor
struct StoryExtensionsAndStateHubSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case presetTasks = "预设任务"
        case charactersAndState = "人物与随身"
        case importedScripts = "已导入脚本"

        var id: String { rawValue }
    }

    let sessionID: UUID
    let presetID: String?
    let protagonistName: String?
    let defaultWorldGenre: StoryWorldGenre
    let latestStageSummary: String?
    let hasModelConfig: Bool
    let isRunningStageSummary: Bool
    let isOtherBusy: Bool
    let service: LibraryService?
    let appearance: LibraryAppearance
    let onRunStageSummary: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Tab = .presetTasks
    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var activeScriptPlugin: StoryDeclarativePluginSpec?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("扩展与状态分区", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .background(appearance.page)
                .accessibilityIdentifier("story.extensionsHub.segmented")

                Divider()
                    .overlay(appearance.edge.opacity(0.6))

                Group {
                    switch selectedTab {
                    case .presetTasks:
                        StoryPresetScheduledTasksSheet(
                            sessionID: sessionID,
                            presetID: presetID,
                            service: service,
                            appearance: appearance,
                            embedded: true
                        )
                    case .charactersAndState:
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                StoryContinuityAndSummarySection(
                                    sessionID: sessionID,
                                    latestStageSummary: latestStageSummary,
                                    hasModelConfig: hasModelConfig,
                                    isRunningStageSummary: isRunningStageSummary,
                                    isOtherBusy: isOtherBusy,
                                    appearance: appearance,
                                    onRunStageSummary: onRunStageSummary
                                )

                                StoryCharacterVisualManagerSheet(
                                    sessionID: sessionID,
                                    protagonistName: protagonistName,
                                    appearance: appearance,
                                    defaultWorldGenre: defaultWorldGenre,
                                    embedded: true
                                )
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                        .background(appearance.page.ignoresSafeArea())
                    case .importedScripts:
                        importedScriptsTabContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("扩展与状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.extensionsHub.close")
                }
            }
            .onAppear {
                importedPlugins = StoryDeclarativePluginSettings.loadAll()
            }
            .sheet(item: $activeScriptPlugin) { plugin in
                let hostTask = StoryPresetScheduledTask(
                    id: plugin.id,
                    name: plugin.name,
                    commands: plugin.scriptSource ?? "",
                    interval: 0,
                    floorType: "all",
                    triggerTiming: "after_ai",
                    disabled: false,
                    buttonActivated: true,
                    autoEnabled: false,
                    extractRegex: StoryPresetScheduledTask.defaultExtractRegex,
                    scaffold: [],
                    specialIndex: nil,
                    specialRoleType: nil,
                    historyDepth: nil,
                    includeWorldInfo: false,
                    userPrefEnabled: false,
                    userPrefRole: "user",
                    userPrefBefore: "",
                    userPrefAfter: "",
                    userPrefInsertAt: nil,
                    userPrefText: "",
                    cleanAnchors: [],
                    cleanBlockTags: [],
                    cleanStripComments: false,
                    archiveCallEnabled: false,
                    archiveAutoSync: false,
                    archiveEntries: [:]
                )
                let emptyVersion = StoryPresetVersion(
                    summary: StoryPresetSummary(id: "tavern-script", name: plugin.name, canSelect: true),
                    entries: [],
                    issues: [],
                    parameters: [:],
                    ignoredFields: [],
                    regexRules: []
                )
                StoryTaskJSWebViewSheet(
                    sessionID: sessionID,
                    task: hostTask,
                    version: emptyVersion,
                    variables: [:],
                    service: service,
                    appearance: appearance,
                    onVersionUpdated: { _ in },
                    onVariablesUpdated: { _ in }
                )
            }
        }
        .accessibilityIdentifier("story.extensionsHub.sheet")
    }

    private var importedScriptsTabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if importedPlugins.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("暂无已导入脚本", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("在「酒馆工坊」导入第三方声明式插件或扩展脚本后，可在此统一开关或打开脚本面板。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ForEach(importedPlugins) { plugin in
                        importedPluginCard(plugin)
                    }
                }
            }
            .padding(16)
        }
        .background(appearance.page.ignoresSafeArea())
    }

    private func importedPluginCard(_ plugin: StoryDeclarativePluginSpec) -> some View {
        let hasScript = !(plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(plugin.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    if !plugin.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(plugin.summary)
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Toggle(
                    "启用脚本",
                    isOn: Binding(
                        get: { plugin.enabled },
                        set: { enabled in
                            if let idx = importedPlugins.firstIndex(where: { $0.id == plugin.id }) {
                                importedPlugins[idx] = StoryDeclarativePluginSettings.updatingEnabled(importedPlugins[idx], to: enabled)
                                StoryDeclarativePluginSettings.saveAll(importedPlugins)
                            }
                        }
                    )
                )
                .labelsHidden()
                .tint(appearance.accent)
            }

            if hasScript {
                Button {
                    activeScriptPlugin = plugin
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal.fill")
                            .font(.caption.weight(.semibold))
                        Text("打开脚本面板")
                            .font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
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

// MARK: - <<taskjs>> WebView Host Sheet

@MainActor
struct StoryTaskJSWebViewSheet: View {
    let sessionID: UUID
    let task: StoryPresetScheduledTask
    let version: StoryPresetVersion
    let variables: [String: String]
    let service: LibraryService?
    let appearance: LibraryAppearance
    let onVersionUpdated: (StoryPresetVersion) -> Void
    let onVariablesUpdated: ([String: String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var bridgeNotice: String?
    @State private var isRunningTask = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let bridgeNotice, !bridgeNotice.isEmpty {
                    HStack(spacing: 6) {
                        if isRunningTask {
                            ProgressView().tint(appearance.accent).scaleEffect(0.75)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.accent)
                        }
                        Text(bridgeNotice)
                            .font(.caption)
                            .foregroundStyle(appearance.foreground)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(appearance.surface)
                }

                StoryTaskJSWebViewRepresentable(
                    sessionID: sessionID,
                    task: task,
                    version: version,
                    variables: variables,
                    service: service,
                    onNotice: { msg in
                        bridgeNotice = msg
                    },
                    onRunningChanged: { running in
                        isRunningTask = running
                    },
                    onVersionUpdated: onVersionUpdated,
                    onVariablesUpdated: onVariablesUpdated,
                    onClose: {
                        dismiss()
                    }
                )
                .ignoresSafeArea(edges: .bottom)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle(task.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
            }
        }
    }
}

@MainActor
struct StoryTaskJSWebViewRepresentable: UIViewRepresentable {
    let sessionID: UUID
    let task: StoryPresetScheduledTask
    let version: StoryPresetVersion
    let variables: [String: String]
    let service: LibraryService?
    let onNotice: (String) -> Void
    let onRunningChanged: (Bool) -> Void
    let onVersionUpdated: (StoryPresetVersion) -> Void
    let onVariablesUpdated: ([String: String]) -> Void
    var onClose: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "xbTaskBridge")
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        context.coordinator.webView = webView
        context.coordinator.loadScriptHTML(into: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: StoryTaskJSWebViewRepresentable
        weak var webView: WKWebView?
        private var currentVersion: StoryPresetVersion
        private var currentVariables: [String: String]

        init(parent: StoryTaskJSWebViewRepresentable) {
            self.parent = parent
            self.currentVersion = parent.version
            self.currentVariables = parent.variables
        }

        func loadScriptHTML(into webView: WKWebView) {
            let html = makeHTML()
            webView.loadHTMLString(html, baseURL: URL(string: "https://localhost/"))
        }

        func makeHTML() -> String {
            let rawScript = Self.stripTaskJSTag(from: parent.task.commands)
            let rewrittenScript = Self.rewriteRelativeImports(in: rawScript)
            let tasksPayload = Self.serializeTasksForJS(currentVersion.scheduledTasks)
            let oaiSettingsPayload = Self.serializeOAISettingsForJS(currentVersion.entries)
            let variablesPayload = Self.serializeVariablesForJS(currentVariables)
            let presetNameJSON = Self.jsonLiteral(currentVersion.summary.name)
            let scriptBase64 = Data(rewrittenScript.utf8).base64EncodedString()

            return """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
              <style>
                body {
                  margin: 0;
                  padding: 12px;
                  font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                  background: #14161d;
                  color: #eef1f8;
                }
              </style>
              <script>
              (function() {
                const presetName = \(presetNameJSON);
                const initialTasks = \(tasksPayload);
                const initialOAISettings = \(oaiSettingsPayload);
                let currentVariables = \(variablesPayload);
                const presetTaskMap = {};
                presetTaskMap[presetName] = initialTasks;

                const extSettings = {
                  LittleWhiteBox: {
                    tasksEnabled: true,
                    presetTasks: presetTaskMap
                  },
                  xiaobai_ext: {
                    tasksEnabled: true,
                    presetTasks: presetTaskMap,
                    scheduledTasks: initialTasks
                  }
                };

                function postBridge(payload) {
                  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                    window.webkit.messageHandlers.xbTaskBridge.postMessage(payload);
                  }
                }

                function syncPresetEntriesToHost() {
                  const oai = window.__stOpenAIModule && window.__stOpenAIModule.oai_settings;
                  if (!oai) return;
                  const orderGroup = Array.isArray(oai.prompt_order) && oai.prompt_order.length > 0
                    ? oai.prompt_order[0]
                    : null;
                  const orderList = (orderGroup && Array.isArray(orderGroup.order)) ? orderGroup.order : [];
                  postBridge({
                    type: 'syncPresetEntries',
                    order: orderList,
                    prompts: Array.isArray(oai.prompts) ? oai.prompts : []
                  });
                }

                function saveAllToHost() {
                  syncPresetEntriesToHost();
                  postBridge({ type: 'saveAllTasks', tasks: initialTasks });
                }

                window.__stScriptModule = {
                  saveSettings: saveAllToHost,
                  saveSettingsDebounced: saveAllToHost,
                  eventSource: {
                    on: function(ev, fn) { if (window.TavernHelper) window.TavernHelper.eventOn(ev, fn); },
                    emit: function(ev) {
                      if (window.TavernHelper) {
                        const args = Array.prototype.slice.call(arguments, 1);
                        return window.TavernHelper.eventEmit.apply(window.TavernHelper, [ev].concat(args));
                      }
                    }
                  },
                  event_types: {}
                };

                window.__stOpenAIModule = {
                  oai_settings: initialOAISettings,
                  sendOpenAIRequest: async function() { return ''; }
                };

                window.__stWorldInfoModule = {
                  world_info: {},
                  selected_world_info: [],
                  loadWorldInfo: async function() { return { entries: {} }; },
                  saveWorldInfo: async function() { return true; }
                };

                window.oai_settings = initialOAISettings;

                window.toastr = {
                  info: function(msg) { postBridge({ type: 'toast', level: 'info', message: String(msg || '') }); },
                  success: function(msg) { postBridge({ type: 'toast', level: 'success', message: String(msg || '') }); },
                  warning: function(msg) { postBridge({ type: 'toast', level: 'warning', message: String(msg || '') }); },
                  error: function(msg) { postBridge({ type: 'toast', level: 'error', message: String(msg || '') }); }
                };

                const pendingHostCalls = {};
                let nextHostCallId = 1;

                window.__stResolveHostCall = function(callId, result, error) {
                  const entry = pendingHostCalls[callId];
                  if (!entry) return;
                  delete pendingHostCalls[callId];
                  if (error) {
                    entry.reject(new Error(String(error)));
                  } else {
                    entry.resolve(result !== undefined && result !== null ? result : '');
                  }
                };

                const eventListeners = {};

                function deepMergeObject(target, source) {
                  if (!target || typeof target !== 'object' || !source || typeof source !== 'object') return target;
                  Object.keys(source).forEach(function(key) {
                    const srcVal = source[key];
                    const tgtVal = target[key];
                    if (srcVal && typeof srcVal === 'object' && !Array.isArray(srcVal) &&
                        tgtVal && typeof tgtVal === 'object' && !Array.isArray(tgtVal)) {
                      deepMergeObject(tgtVal, srcVal);
                    } else {
                      target[key] = srcVal;
                    }
                  });
                  return target;
                }

                window.TavernHelper = {
                  getVariables: function(opts) {
                    return Object.assign({}, currentVariables);
                  },
                  replaceVariables: function(nextVars, opts) {
                    if (nextVars && typeof nextVars === 'object') {
                      const normalized = {};
                      Object.keys(nextVars).forEach(function(k) {
                        const v = nextVars[k];
                        normalized[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                      });
                      currentVariables = normalized;
                      postBridge({ type: 'replaceVariables', variables: currentVariables });
                    }
                    return Object.assign({}, currentVariables);
                  },
                  eventOn: function(eventName, handler) {
                    const key = String(eventName || '');
                    if (!key || typeof handler !== 'function') return function() {};
                    if (!eventListeners[key]) eventListeners[key] = [];
                    eventListeners[key].push(handler);
                    return function() {
                      if (!eventListeners[key]) return;
                      eventListeners[key] = eventListeners[key].filter(function(fn) { return fn !== handler; });
                    };
                  },
                  eventEmit: async function(eventName) {
                    const key = String(eventName || '');
                    const args = Array.prototype.slice.call(arguments, 1);
                    const list = eventListeners[key] ? eventListeners[key].slice() : [];
                    for (let i = 0; i < list.length; i++) {
                      try {
                        await list[i].apply(null, args);
                      } catch (_) {}
                    }
                    postBridge({ type: 'eventEmit', event: key });
                    return true;
                  },
                  generateRaw: function(opts) {
                    const callId = 'call_' + (nextHostCallId++);
                    let promptText = '';
                    let systemPromptText = null;
                    if (typeof opts === 'string') {
                      promptText = opts;
                    } else if (opts && typeof opts === 'object') {
                      if (typeof opts.prompt === 'string') {
                        promptText = opts.prompt;
                      } else if (typeof opts.user_input === 'string') {
                        promptText = opts.user_input;
                      } else if (Array.isArray(opts.ordered_prompts)) {
                        const parts = [];
                        for (let i = 0; i < opts.ordered_prompts.length; i++) {
                          const item = opts.ordered_prompts[i];
                          if (typeof item === 'string') {
                            parts.push(item);
                          } else if (item && typeof item.content === 'string') {
                            if (item.role === 'system' && !systemPromptText) {
                              systemPromptText = item.content;
                            } else {
                              parts.push(item.content);
                            }
                          }
                        }
                        promptText = parts.join('\\n\\n');
                      }
                      if (typeof opts.systemPrompt === 'string') {
                        systemPromptText = opts.systemPrompt;
                      } else if (typeof opts.system_prompt === 'string') {
                        systemPromptText = opts.system_prompt;
                      }
                    }
                    return new Promise(function(resolve, reject) {
                      pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                      postBridge({
                        type: 'generateRaw',
                        callId: callId,
                        prompt: promptText,
                        systemPrompt: systemPromptText
                      });
                    });
                  },
                  generateQuietPrompt: function(opts) {
                    if (typeof opts === 'string') {
                      return window.TavernHelper.generateRaw({ prompt: opts });
                    }
                    if (opts && typeof opts === 'object') {
                      const qPrompt = opts.quiet_prompt || opts.quietPrompt || opts.prompt || '';
                      return window.TavernHelper.generateRaw({
                        prompt: String(qPrompt),
                        systemPrompt: opts.systemPrompt || opts.system_prompt || null
                      });
                    }
                    return window.TavernHelper.generateRaw('');
                  },
                  triggerSlash: async function(cmd) {
                    postBridge({ type: 'stscript', command: String(cmd || '') });
                    return '';
                  }
                };

                window.getVariables = window.TavernHelper.getVariables;
                window.replaceVariables = window.TavernHelper.replaceVariables;
                window.eventOn = window.TavernHelper.eventOn;
                window.eventEmit = window.TavernHelper.eventEmit;
                window.generateRaw = window.TavernHelper.generateRaw;
                window.generateQuietPrompt = window.TavernHelper.generateQuietPrompt;
                window.triggerSlash = window.TavernHelper.triggerSlash;

                window.SillyTavern = {
                  getContext: function() {
                    return {
                      extensionSettings: extSettings,
                      chatCompletionSettings: initialOAISettings,
                      oai_settings: initialOAISettings,
                      chat: [],
                      name1: 'User',
                      name2: 'Character',
                      getPresetManager: function() {
                        return {
                          getSelectedPresetName: function() { return presetName; },
                          getCompletionPresetByName: function() { return initialOAISettings; }
                        };
                      },
                      saveSettings: saveAllToHost,
                      saveSettingsDebounced: saveAllToHost,
                      generateRaw: window.TavernHelper.generateRaw,
                      generateQuietPrompt: window.TavernHelper.generateQuietPrompt
                    };
                  }
                };

                window.STscript = async function(cmd) {
                  postBridge({ type: 'stscript', command: String(cmd || '') });
                  return '';
                };

                window.XBTasks = {
                  list: function() { return initialTasks; },
                  find: function(name, scope) {
                    for (let i = 0; i < initialTasks.length; i++) {
                      if (initialTasks[i].name === name || initialTasks[i].id === name) {
                        return initialTasks[i];
                      }
                    }
                    return null;
                  },
                  setProps: async function(name, props, scope) {
                    const target = window.XBTasks.find(name, scope);
                    if (target && props && typeof props === 'object') {
                      deepMergeObject(target, props);
                      if (props.x && props.x.LittleWhiteBox) {
                        target.LittleWhiteBox = target.LittleWhiteBox || {};
                        deepMergeObject(target.LittleWhiteBox, props.x.LittleWhiteBox);
                        deepMergeObject(target, props.x.LittleWhiteBox);
                      }
                    }
                    postBridge({ type: 'setProps', name: String(name || ''), props: props || {} });
                    return true;
                  }
                };

                const manualRunCallable = async function(nameOrId) {
                  const targetName = String(nameOrId || '').replace(/^task:/, '');
                  postBridge({ type: 'runTask', name: targetName });
                  return true;
                };
                window.__xbManualRunTasks = new Proxy(manualRunCallable, {
                  set: function(target, prop, value) {
                    target[prop] = value;
                    if (value) {
                      const targetName = String(prop || '').replace(/^task:/, '');
                      postBridge({ type: 'runTask', name: targetName });
                    }
                    return true;
                  }
                });
              })();
              </script>
            </head>
            <body>
              <button id="update_oai_preset" style="display:none"></button>
              <div id="xb-taskjs-host"></div>
              <script>
              (function() {
                const updateBtn = document.getElementById('update_oai_preset');
                if (updateBtn) {
                  updateBtn.addEventListener('click', function() {
                    if (window.SillyTavern && window.SillyTavern.getContext) {
                      window.SillyTavern.getContext().saveSettings();
                    }
                  });
                }

                const seenVisiblePanels = new Set();
                let closePosted = false;
                const panelObserver = new MutationObserver(function() {
                  const panels = document.querySelectorAll('[id^="xb_task_panel"]');
                  for (let i = 0; i < panels.length; i++) {
                    const el = panels[i];
                    const id = el.id || ('panel_' + i);
                    const isHidden = (el.style && el.style.display === 'none') || el.hidden;
                    if (!isHidden) {
                      seenVisiblePanels.add(id);
                    } else if (seenVisiblePanels.has(id) && !closePosted) {
                      closePosted = true;
                      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                        window.webkit.messageHandlers.xbTaskBridge.postMessage({ type: 'closePanel' });
                      }
                    }
                  }
                });
                if (document.body) {
                  panelObserver.observe(document.body, {
                    attributes: true,
                    childList: true,
                    subtree: true,
                    attributeFilter: ['style', 'class', 'hidden']
                  });
                }
              })();
              (async function() {
                try {
                  const b64 = "\(scriptBase64)";
                  const binary = atob(b64);
                  const bytes = new Uint8Array(binary.length);
                  for (let i = 0; i < binary.length; i++) {
                    bytes[i] = binary.charCodeAt(i);
                  }
                  const source = new TextDecoder('utf-8').decode(bytes);
                  const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
                  const fn = new AsyncFunction(source);
                  await fn();
                } catch (err) {
                  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                    window.webkit.messageHandlers.xbTaskBridge.postMessage({
                      type: 'toast',
                      level: 'error',
                      message: '脚本执行异常: ' + (err && err.message ? err.message : String(err))
                    });
                  }
                }
              })();
              </script>
            </body>
            </html>
            """
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String else { return }
            switch type {
            case "toast":
                if let msg = dict["message"] as? String, !msg.isEmpty {
                    parent.onNotice(msg)
                }
            case "setProps":
                let targetName = (dict["name"] as? String) ?? parent.task.name
                let props = (dict["props"] as? [String: Any]) ?? [:]
                Task { await applySetProps(targetName: targetName, props: props) }
            case "saveAllTasks":
                if let tasksArray = dict["tasks"] as? [[String: Any]] {
                    Task { await applySaveAllTasks(tasksArray) }
                }
            case "syncPresetEntries":
                let orderArray = (dict["order"] as? [[String: Any]]) ?? []
                let promptsArray = (dict["prompts"] as? [[String: Any]]) ?? []
                Task { await applySyncPresetEntries(order: orderArray, prompts: promptsArray) }
            case "replaceVariables":
                if let rawVars = dict["variables"] as? [String: Any] {
                    Task { await applyReplaceVariables(rawVars) }
                }
            case "generateRaw":
                let callId = (dict["callId"] as? String) ?? ""
                let prompt = (dict["prompt"] as? String) ?? ""
                let systemPrompt = dict["systemPrompt"] as? String
                Task { await handleGenerateRaw(callId: callId, prompt: prompt, systemPrompt: systemPrompt) }
            case "runTask", "manualRun":
                let targetName = (dict["name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "^task:", with: "", options: .regularExpression) ?? ""
                Task { await triggerManualRun(targetName: targetName) }
            case "closePanel":
                parent.onClose()
            case "stscript":
                if let cmd = dict["command"] as? String, !cmd.isEmpty {
                    parent.onNotice("已执行脚本命令：\(cmd)")
                }
            default:
                break
            }
        }

        private func applySetProps(targetName: String, props: [String: Any]) async {
            guard let service = parent.service else { return }
            var updated = currentVersion
            guard let idx = updated.scheduledTasks.firstIndex(where: { $0.name == targetName || $0.id == targetName }) else {
                return
            }
            Self.mergeJSProps(props, into: &updated.scheduledTasks[idx])
            do {
                let saved = try await service.updateStoryPresetVersion(updated)
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已同步「\(updated.scheduledTasks[idx].name)」配置。")
            } catch {
                parent.onNotice("保存任务属性失败：\(error.localizedDescription)")
            }
        }

        private func applySaveAllTasks(_ tasksArray: [[String: Any]]) async {
            guard let service = parent.service else { return }
            var updated = currentVersion
            var changed = false
            for item in tasksArray {
                let id = (item["id"] as? String) ?? ""
                let name = (item["name"] as? String) ?? id
                if let idx = updated.scheduledTasks.firstIndex(where: { $0.id == id || $0.name == name }) {
                    Self.mergeJSProps(item, into: &updated.scheduledTasks[idx])
                    changed = true
                }
            }
            guard changed else { return }
            do {
                let saved = try await service.updateStoryPresetVersion(updated)
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已保存脚本面板配置。")
            } catch {
                parent.onNotice("保存配置失败：\(error.localizedDescription)")
            }
        }

        private func applySyncPresetEntries(order: [[String: Any]], prompts: [[String: Any]]) async {
            guard let service = parent.service else { return }
            var enabledByIdentifier: [String: Bool] = [:]
            for item in prompts {
                if let id = item["identifier"] as? String, let enabled = item["enabled"] as? Bool {
                    enabledByIdentifier[id] = enabled
                }
            }
            for item in order {
                if let id = item["identifier"] as? String, let enabled = item["enabled"] as? Bool {
                    enabledByIdentifier[id] = enabled
                }
            }
            guard !enabledByIdentifier.isEmpty else { return }
            var updated = currentVersion
            var changed = false
            for idx in updated.entries.indices {
                let old = updated.entries[idx]
                if let nextEnabled = enabledByIdentifier[old.identifier], nextEnabled != old.enabled {
                    updated.entries[idx] = StoryPresetEntry(
                        identifier: old.identifier,
                        name: old.name,
                        role: old.role,
                        enabled: nextEnabled,
                        content: old.content,
                        isHistory: old.isHistory,
                        injectionPosition: old.injectionPosition,
                        injectionDepth: old.injectionDepth,
                        injectionOrder: old.injectionOrder
                    )
                    changed = true
                }
            }
            guard changed else { return }
            do {
                let saved = try await service.updateStoryPresetVersion(updated)
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已同步预设条目开关。")
            } catch {
                parent.onNotice("同步预设条目失败：\(error.localizedDescription)")
            }
        }

        private func applyReplaceVariables(_ rawVars: [String: Any]) async {
            guard let service = parent.service else { return }
            var normalized: [String: String] = [:]
            for (key, value) in rawVars {
                if let str = value as? String {
                    normalized[key] = str
                } else if let num = value as? NSNumber {
                    normalized[key] = num.stringValue
                } else if JSONSerialization.isValidJSONObject(value),
                          let data = try? JSONSerialization.data(withJSONObject: value),
                          let str = String(data: data, encoding: .utf8) {
                    normalized[key] = str
                }
            }
            currentVariables = normalized
            do {
                try await service.importStoryVariables(
                    StoryVariableSnapshot(sessionID: parent.sessionID, values: normalized)
                )
                parent.onVariablesUpdated(normalized)
            } catch {
                parent.onNotice("更新变量失败：\(error.localizedDescription)")
            }
        }

        private func handleGenerateRaw(callId: String, prompt: String, systemPrompt: String?) async {
            guard !callId.isEmpty else { return }
            guard let service = parent.service else {
                await resolveHostCall(callId: callId, result: nil, error: "服务不可用")
                return
            }
            parent.onRunningChanged(true)
            defer { parent.onRunningChanged(false) }
            do {
                let output = try await service.runStoryHostRawGeneration(
                    sessionID: parent.sessionID,
                    prompt: prompt,
                    systemPrompt: systemPrompt
                )
                await resolveHostCall(callId: callId, result: output, error: nil)
            } catch {
                await resolveHostCall(callId: callId, result: nil, error: error.localizedDescription)
            }
        }

        private func resolveHostCall(callId: String, result: String?, error: String?) async {
            guard let webView else { return }
            let callIdJSON = Self.jsonLiteral(callId)
            let resultJSON = result.map { Self.jsonLiteral($0) } ?? "null"
            let errorJSON = error.map { Self.jsonLiteral($0) } ?? "null"
            let js = "window.__stResolveHostCall && window.__stResolveHostCall(\(callIdJSON), \(resultJSON), \(errorJSON));"
            _ = try? await webView.evaluateJavaScript(js)
        }

        private func triggerManualRun(targetName: String) async {
            guard let service = parent.service else { return }
            let resolvedTask = currentVersion.scheduledTasks.first(where: {
                $0.name == targetName || $0.id == targetName
            }) ?? currentVersion.scheduledTasks.first(where: { !$0.scaffold.isEmpty }) ?? parent.task
            parent.onRunningChanged(true)
            parent.onNotice("正在运行「\(resolvedTask.name)」…")
            defer { parent.onRunningChanged(false) }
            do {
                let extracted = try await service.runStoryPresetScheduledTask(
                    sessionID: parent.sessionID,
                    taskID: resolvedTask.id,
                    presetID: currentVersion.summary.id
                )
                let latestVars = try await service.storyTavernVariables(sessionID: parent.sessionID)
                currentVariables = latestVars
                parent.onVariablesUpdated(latestVars)
                parent.onNotice(
                    extracted.isEmpty
                        ? "「\(resolvedTask.name)」运行完成。"
                        : "「\(resolvedTask.name)」已更新 \(extracted.count) 项变量。"
                )
            } catch {
                parent.onNotice("运行「\(resolvedTask.name)」失败：\(error.localizedDescription)")
            }
        }

        static func stripTaskJSTag(from commands: String) -> String {
            var result = commands.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = result.range(of: "<<taskjs>>", options: [.caseInsensitive]) {
                result = String(result[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let endRange = result.range(of: "<</taskjs>>", options: [.caseInsensitive, .backwards]) {
                result = String(result[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return result
        }

        static func rewriteRelativeImports(in source: String) -> String {
            let rules: [(pattern: String, replacement: String)] = [
                (#"import\s*\(\s*['"](\/script\.js|\.\.?\/[^'"]*script\.js)['"]\s*\)"#, "Promise.resolve(window.__stScriptModule)"),
                (#"import\s*\(\s*['"](\/scripts\/openai\.js|\.\.?\/[^'"]*openai\.js)['"]\s*\)"#, "Promise.resolve(window.__stOpenAIModule)"),
                (#"import\s*\(\s*['"](\/scripts\/world-info\.js|\.\.?\/[^'"]*world-info\.js)['"]\s*\)"#, "Promise.resolve(window.__stWorldInfoModule)")
            ]
            var output = source
            for rule in rules {
                if let regex = try? NSRegularExpression(pattern: rule.pattern) {
                    let range = NSRange(output.startIndex..<output.endIndex, in: output)
                    output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: rule.replacement)
                }
            }
            return output
        }

        static func mergeJSProps(_ props: [String: Any], into task: inout StoryPresetScheduledTask) {
            if let disabled = props["disabled"] as? Bool {
                task.disabled = disabled
                task.autoEnabled = !disabled
            }
            if let autoEnabled = props["autoEnabled"] as? Bool {
                task.autoEnabled = autoEnabled
            }
            if let interval = props["interval"] as? Int {
                task.interval = max(0, interval)
            } else if let intervalNum = props["interval"] as? NSNumber {
                task.interval = max(0, intervalNum.intValue)
            }
            if let floorType = props["floorType"] as? String {
                task.floorType = floorType
            }
            if let triggerTiming = props["triggerTiming"] as? String {
                task.triggerTiming = triggerTiming
            }
            if let buttonActivated = props["buttonActivated"] as? Bool {
                task.buttonActivated = buttonActivated
            }
            let box = (props["x"] as? [String: Any])?["LittleWhiteBox"] as? [String: Any]
                ?? (props["LittleWhiteBox"] as? [String: Any])
                ?? props
            if let autoEnabled = box["autoEnabled"] as? Bool {
                task.autoEnabled = autoEnabled
            }
            if let extractRegex = box["extractRegex"] as? String {
                task.extractRegex = extractRegex
            }
            if let tpl = (box["tpl"] as? [String: Any]) ?? (box["tplRaw"] as? [String: Any]) {
                if let depth = tpl["historyDepth"] as? Int {
                    task.historyDepth = depth
                } else if let depthNum = tpl["historyDepth"] as? NSNumber {
                    task.historyDepth = depthNum.intValue
                }
                if let includeWI = tpl["includeWorldInfo"] as? Bool {
                    task.includeWorldInfo = includeWI
                }
                if let specialIdx = tpl["specialIndex"] as? Int {
                    task.specialIndex = specialIdx
                } else if let specialIdxNum = tpl["specialIndex"] as? NSNumber {
                    task.specialIndex = specialIdxNum.intValue
                } else if tpl["specialIndex"] is NSNull {
                    task.specialIndex = nil
                }
                if let specialRole = tpl["specialRoleType"] as? String {
                    task.specialRoleType = specialRole
                } else if tpl["specialRoleType"] is NSNull {
                    task.specialRoleType = nil
                }
                if let rawScaffold = tpl["scaffold"] as? [[String: Any]] {
                    task.scaffold = rawScaffold.compactMap { item in
                        guard let text = item["text"] as? String else { return nil }
                        let role = (item["role"] as? String) ?? "user"
                        return StoryPresetTaskMessage(role: role, text: text)
                    }
                }
            }
            if let pref = box["userPref"] as? [String: Any] {
                if let enabled = pref["enabled"] as? Bool {
                    task.userPrefEnabled = enabled
                }
                if let text = pref["text"] as? String {
                    task.userPrefText = text
                }
                if let role = pref["role"] as? String {
                    task.userPrefRole = role
                }
                if let before = pref["before"] as? String {
                    task.userPrefBefore = before
                }
                if let after = pref["after"] as? String {
                    task.userPrefAfter = after
                }
                if let insertAt = pref["insertAt"] as? Int {
                    task.userPrefInsertAt = insertAt
                } else if let insertAtNum = pref["insertAt"] as? NSNumber {
                    task.userPrefInsertAt = insertAtNum.intValue
                } else if pref["insertAt"] is NSNull {
                    task.userPrefInsertAt = nil
                }
            }
            if let clean = box["clean"] as? [String: Any] {
                if let anchors = clean["anchors"] as? [String] {
                    task.cleanAnchors = anchors
                }
                if let blockTags = clean["blockTags"] as? [String] {
                    task.cleanBlockTags = blockTags
                }
                if let stripComments = clean["stripComments"] as? Bool {
                    task.cleanStripComments = stripComments
                }
            }
            if let archive = box["archiveCall"] as? [String: Any] {
                if let enabled = archive["enabled"] as? Bool {
                    task.archiveCallEnabled = enabled
                }
                if let autoSync = archive["autoSync"] as? Bool {
                    task.archiveAutoSync = autoSync
                }
                if let entries = archive["entries"] as? [String: [String: Any]] {
                    var parsedEntries = task.archiveEntries
                    for (key, dict) in entries {
                        let existing = parsedEntries[key]
                        let enabled = (dict["enabled"] as? Bool) ?? existing?.enabled ?? false
                        let position = (dict["position"] as? String) ?? existing?.position ?? "at_depth"
                        let role = (dict["role"] as? String) ?? existing?.role ?? "system"
                        let order = (dict["order"] as? Int) ?? (dict["order"] as? NSNumber)?.intValue ?? existing?.order ?? 100
                        let depth = (dict["depth"] as? Int) ?? (dict["depth"] as? NSNumber)?.intValue ?? existing?.depth ?? 4
                        let probability = (dict["probability"] as? Int) ?? (dict["probability"] as? NSNumber)?.intValue ?? existing?.probability ?? 100
                        parsedEntries[key] = StoryPresetTaskArchiveRule(
                            enabled: enabled,
                            position: position,
                            role: role,
                            order: order,
                            depth: depth,
                            probability: probability
                        )
                    }
                    task.archiveEntries = parsedEntries
                }
            }
        }

        static func serializeTasksForJS(_ tasks: [StoryPresetScheduledTask]) -> String {
            let objects: [[String: Any]] = tasks.map { t in
                let scaffoldArr: [[String: Any]] = t.scaffold.map { ["role": $0.role, "text": $0.text] }
                let tplDict: [String: Any] = [
                    "scaffold": scaffoldArr,
                    "historyDepth": t.historyDepth ?? 5,
                    "includeWorldInfo": t.includeWorldInfo,
                    "specialIndex": t.specialIndex.map { $0 as Any } ?? NSNull(),
                    "specialRoleType": t.specialRoleType.map { $0 as Any } ?? NSNull()
                ]
                let prefDict: [String: Any] = [
                    "enabled": t.userPrefEnabled,
                    "role": t.userPrefRole,
                    "before": t.userPrefBefore,
                    "after": t.userPrefAfter,
                    "insertAt": t.userPrefInsertAt.map { $0 as Any } ?? NSNull(),
                    "text": t.userPrefText
                ]
                let cleanDict: [String: Any] = [
                    "anchors": t.cleanAnchors,
                    "blockTags": t.cleanBlockTags,
                    "stripComments": t.cleanStripComments
                ]
                var archiveEntriesDict: [String: [String: Any]] = [:]
                for (key, rule) in t.archiveEntries {
                    archiveEntriesDict[key] = [
                        "enabled": rule.enabled,
                        "position": rule.position,
                        "role": rule.role,
                        "order": rule.order,
                        "depth": rule.depth,
                        "probability": rule.probability
                    ]
                }
                let archiveCallDict: [String: Any] = [
                    "enabled": t.archiveCallEnabled,
                    "autoSync": t.archiveAutoSync,
                    "entries": archiveEntriesDict
                ]
                let genDict: [String: Any] = [:]
                let apiDict: [String: Any] = [:]
                let lwbDict: [String: Any] = [
                    "autoEnabled": t.autoEnabled,
                    "extractRegex": t.extractRegex,
                    "tpl": tplDict,
                    "tplRaw": tplDict,
                    "userPref": prefDict,
                    "clean": cleanDict,
                    "archiveCall": archiveCallDict,
                    "gen": genDict,
                    "api": apiDict
                ]
                return [
                    "id": t.id,
                    "name": t.name,
                    "commands": t.commands,
                    "interval": t.interval,
                    "floorType": t.floorType,
                    "triggerTiming": t.triggerTiming,
                    "disabled": t.disabled,
                    "buttonActivated": t.buttonActivated,
                    "autoEnabled": t.autoEnabled,
                    "extractRegex": t.extractRegex,
                    "tpl": tplDict,
                    "tplRaw": tplDict,
                    "userPref": prefDict,
                    "clean": cleanDict,
                    "archiveCall": archiveCallDict,
                    "gen": genDict,
                    "api": apiDict,
                    "x": ["LittleWhiteBox": lwbDict],
                    "LittleWhiteBox": lwbDict
                ]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: objects),
                  let str = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return str
        }

        static func serializeOAISettingsForJS(_ entries: [StoryPresetEntry]) -> String {
            let prompts: [[String: Any]] = entries.map { entry in
                [
                    "identifier": entry.identifier,
                    "name": entry.name,
                    "role": entry.role,
                    "enabled": entry.enabled,
                    "content": entry.content,
                    "marker": entry.isHistory,
                    "injection_position": entry.injectionPosition,
                    "injection_depth": entry.injectionDepth,
                    "injection_order": entry.injectionOrder
                ]
            }
            let order: [[String: Any]] = entries.map { entry in
                [
                    "identifier": entry.identifier,
                    "enabled": entry.enabled
                ]
            }
            let payload: [String: Any] = [
                "prompts": prompts,
                "prompt_order": [
                    [
                        "character_id": 100001,
                        "order": order
                    ]
                ]
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let str = String(data: data, encoding: .utf8) else {
                return "{\"prompts\":[],\"prompt_order\":[{\"character_id\":100001,\"order\":[]}]}"
            }
            return str
        }

        static func serializeVariablesForJS(_ variables: [String: String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: variables),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }

        static func jsonLiteral(_ value: String) -> String {
            guard let data = try? JSONEncoder().encode(value),
                  let str = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return str
        }
    }
}
