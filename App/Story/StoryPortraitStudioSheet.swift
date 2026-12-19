import Combine
import Foundation
import PhotosUI
import ReaderDomain
import SwiftUI
import UIKit

private extension StoryPortraitWork {
    static func preparePreview(sessionID: UUID, genre: StoryWorldGenre) async -> (String, StoryImageStylePreset?, String) {
        (worldPrompt(sessionID, genre: genre), portraitStyle(), StoryWorldSettings.load().portraitPrompt)
    }

    /// Keep the rendered pixels and their orientation. Camera location, maker notes
    /// and other private metadata are not needed by an image model.
    static func importPhoto(_ bytes: Data, sessionID: UUID, sheet: Sheet) async throws -> Sheet {
        try Task.checkCancellation()
        let size = (try? StoryImageModelVault.load()).map { StoryImageGenerator.portraitConfiguration(for: $0).size }
        let requested = size?.lowercased().split(whereSeparator: { $0 == "x" || $0 == "×" }).compactMap { Int($0) }.max()
        let output = try StoryPortraitFiles.renderPhoto(bytes, requested: requested)
        let index = try await turn(sessionID, sheet: sheet)
        let target = try Store.prepareManualPortrait(sheet, sessionID: sessionID, turn: index)
        return try await StoryImageGenerator.importPortraitCandidate(data: output, sheet: target,
                                                                     sessionID: sessionID, turn: index)
    }
}

@MainActor
private final class StoryPortraitStudio: ObservableObject {
    typealias Sheet = StoryCharacterVisualSheet
    let sessionID: UUID
    let profile: StoryCharacterProfile?
    let genre: StoryWorldGenre
    let appearance: LibraryAppearance
    let sourceSession: StorySession?
    @Published private(set) var person: Sheet
    @Published private(set) var saved: Sheet?
    @Published private(set) var configured = false
    @Published private(set) var hasReference = false
    @Published private(set) var working = false
    @Published private(set) var unavailable = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var worldPrompt = ""
    @Published private(set) var direction = ""
    @Published private(set) var style: StoryImageStylePreset?
    @Published var method = StoryPortraitMethod.redesign
    @Published var styling = ""
    @Published var allowFallback = false

    init(sessionID: UUID, sheet: Sheet, profile: StoryCharacterProfile?, genre: StoryWorldGenre,
         appearance: LibraryAppearance, sourceSession: StorySession?) {
        self.sessionID = sessionID
        self.person = sheet
        self.profile = sheet.isProtagonist && profile?.cast?.activePersona?.usesCharacterProfile != false
            ? (profile ?? StoryCharacterAutoPortraitCoordinator.shared.profile(sessionID: sessionID)) : nil
        self.genre = genre
        self.appearance = appearance
        self.sourceSession = sourceSession
    }

    var preview: String {
        StoryImageGenerator.characterPortraitPrompt(for: person, stylePrompt: worldPrompt, profile: profile,
                                                     stylePreset: style, method: method, styling: styling, direction: direction)
    }

    var missing: [String] { person.missingPortraitDetails(profile: profile) }
    var canDrawManually: Bool { person.canManuallyDrawPortrait(profile: profile) }
    var suggestedDetails: [String] { person.suggestedPortraitDetails(profile: profile) }

    private var revision = 0
    func reload() async {
        revision &+= 1
        let token = revision
        let source = await StoryPortraitWork.studioSource(sessionID, id: person.id)
        guard revision == token, !Task.isCancelled else { return }
        let actual = source.person
        if source.hidden || (actual == nil && (saved != nil || person.effectiveTurnIndex > 0)) {
            unavailable = true
            return
        }
        let updated = actual ?? person
        let status = await StoryPortraitWork.status(updated)
        let settings = await StoryPortraitWork.preparePreview(sessionID: sessionID, genre: genre)
        guard revision == token, !Task.isCancelled else { return }
        saved = actual
        person = updated
        configured = status.configured
        hasReference = !status.missingFile && updated.portraitDisplayPath != nil
        if !hasReference { method = .redesign }
        (worldPrompt, style, direction) = settings
    }

    func save(_ edited: Sheet, basedOn source: Sheet) async throws {
        guard source == person else { throw StoryPortraitIssue.stale }
        var edited = edited
        edited.chooseManualFirstPortrait()
        let result = try await StoryPortraitWork.saveEdit(edited, replacing: saved, sessionID: sessionID,
                                                          projection: source, sourceSession: sourceSession)
        publish(result)
    }

    private func ensureProjectedLinks(_ source: Sheet) async throws -> Sheet {
        guard person == source, !unavailable else { throw StoryPortraitIssue.stale }
        if saved == nil && !source.dossier.relations.isEmpty {
            try await save(source, basedOn: source)
        }
        return person
    }

    func change(_ action: StoryPortraitAction) {
        let target = person
        perform { [self] in
            try await StoryPortraitWork.update(action, sheet: target, sessionID: sessionID)
        }
    }

    func approveAndDraw() {
        let target = person
        perform { [self] in
            try await StoryCharacterAutoPortraitCoordinator.shared.drawApprovedBody(
                sessionID: sessionID, sheet: target, genre: genre
            )
        }
    }

    func generate() {
        let consent = allowFallback && !person.isFirstPortraitForNewBody
        let source = person
        let chosenMethod = method
        let changes = styling
        allowFallback = false
        perform { [self] in
            let target = try await ensureProjectedLinks(source)
            return try await StoryCharacterAutoPortraitCoordinator.shared.draw(
                sessionID: sessionID, sheet: target, profile: profile, genre: genre,
                method: chosenMethod, styling: changes, allowFallback: consent
            )
        }
    }

    func upload(_ item: PhotosPickerItem) {
        perform { [self] in
            let source = person
            guard let bytes = try await item.loadTransferable(type: Data.self) else { throw StoryPortraitIssue.invalidImage }
            let target = try await ensureProjectedLinks(source)
            return try await StoryPortraitWork.importPhoto(bytes, sessionID: sessionID, sheet: target)
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Sheet) {
        guard !working else { return }
        working = true
        errorMessage = nil
        Task { @MainActor in
            defer { working = false }
            do {
                let result = try await work()
                publish(result)
                StoryHaptics.success()
            } catch is CancellationError {
                errorMessage = "操作已停止，原有照片仍然保留。"
            } catch {
                errorMessage = StoryPortraitWork.message(error)
            }
            await reload()
        }
    }

    private func publish(_ result: Sheet) {
        revision &+= 1
        saved = result
        person = result
        errorMessage = nil
        StoryCharacterAutoPortraitCoordinator.shared.updated()
    }
}

@MainActor
struct StoryPortraitStudioSheet: View {
    @StateObject private var studio: StoryPortraitStudio
    @ObservedObject private var coordinator = StoryCharacterAutoPortraitCoordinator.shared
    @State private var editing: StoryPortraitTarget?
    @State private var refreshToken = 0
    @Environment(\.dismiss) private var dismiss

    init(sessionID: UUID, sheet: StoryCharacterVisualSheet, protagonistName: String,
         profile: StoryCharacterProfile?, worldGenre: StoryWorldGenre, appearance: LibraryAppearance,
         sourceSession: StorySession? = nil) {
        _studio = StateObject(wrappedValue: StoryPortraitStudio(sessionID: sessionID, sheet: sheet,
                                                               profile: profile, genre: worldGenre, appearance: appearance,
                                                               sourceSession: sourceSession))
    }

    private var person: StoryCharacterVisualSheet { studio.person }
    private var appearance: LibraryAppearance { studio.appearance }
    private var busy: Bool {
        studio.working || coordinator.progress(sessionID: studio.sessionID, id: person.id) != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if studio.unavailable {
                    Text("当前分支的人物资料已经改变，请返回查看。").padding()
                } else {
                    content
                }
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("定妆室")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task(id: "\(coordinator.lastUpdatedToken)-\(refreshToken)") { await studio.reload() }
            .onReceive(NotificationCenter.default.publisher(for: StoryCharacterVisualStore.peopleDidChange)
                .receive(on: DispatchQueue.main)) { note in
                if note.object as? UUID == studio.sessionID { refreshToken &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: StoryImageRuntimeSettings.didChange)
                .receive(on: DispatchQueue.main)) { _ in refreshToken &+= 1 }
            .sheet(item: $editing) { target in
                let source = target.sheet
                StoryCharacterVisualEditorSheet(initial: source, appearance: appearance) { result in
                    try await studio.save(result, basedOn: source)
                }
            }
        }
        .storySheetChrome(appearance)
        .accessibilityIdentifier("story.portraits.studio")
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            header
            if let error = studio.errorMessage, error != person.portraitFailure {
                Text(error).font(.callout).foregroundStyle(appearance.sealAccent)
            }
            if person.portraitRequiresApproval {
                approval
            } else if let candidate = person.portraitCandidate {
                review(candidate)
            } else if !person.portraitLocked {
                StoryPortraitComposer(studio: studio).disabled(busy)
            }
            history
        }
        .padding(.horizontal, LibraryAppearance.horizontalInset)
        .padding(.vertical, 18)
    }

    private var header: some View {
        let identity = person.portraitIdentityDescription(profile: studio.profile)
        return VStack(alignment: .leading, spacing: 10) {
            StoryToolHeading(appearance: appearance, icon: "person.crop.rectangle", title: person.name, detail: identity)
            StoryPortraitStatusLine(sessionID: studio.sessionID, sheet: person, appearance: appearance)
            if let path = person.portraitDisplayPath {
                StoryPortraitPhoto(path: path, title: "当前身份照")
                if let active = person.activePortrait {
                    StoryPortraitReceipt(version: active)
                }
                Button {
                    studio.change(.lock(!person.portraitLocked))
                } label: {
                    Label(person.portraitLocked ? "解锁身份照" : "锁定身份照",
                          systemImage: person.portraitLocked ? "lock.open" : "lock")
                }
                .disabled(busy)
                .accessibilityIdentifier("story.portraits.lock")
            }
            if person.portraitFailure != nil, let prompt = person.portrait.failedPrompt {
                StoryPortraitPrompt(title: "上次定妆使用的描述", prompt: prompt)
            }
            Button {
                editing = StoryPortraitTarget(person)
            } label: {
                Label("核对与修正人物资料", systemImage: "person.text.rectangle")
            }
            .disabled(busy)
            .accessibilityIdentifier("story.portraits.correct")
            Text("在定妆室保存资料不会自动扣费。确认候选照后，才会替换当前身份照。")
                .font(.footnote).foregroundStyle(appearance.secondary)
        }
        .buttonStyle(.borderless)
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("新身体尚未定妆").font(.headline)
            Text("旧身份照不会作为参考。直接绘制只发一次请求，成功即采用。也可以先选图或生成候选照。")
                .font(.callout).foregroundStyle(appearance.secondary)
            if studio.configured && studio.canDrawManually {
                StoryPortraitPrompt(title: "预览新身份与描述", prompt: studio.preview)
                Button("为新身体绘制一张") { studio.approveAndDraw() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("story.portraits.drawApprovedBody")
            }
            Button("同意另行定妆 · 先选图或调整") { studio.change(.approve) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("story.portraits.approveBody")
            if person.portraitDecision != .declined {
                Button("暂不定妆") { studio.change(.decline) }
                    .buttonStyle(.borderless)
            }
        }
        .disabled(busy)
    }

    private func review(_ candidate: StoryPortraitVersion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("候选照").font(.title3.bold())
            StoryPortraitPhoto(path: candidate.displayPath, title: "候选照")
            StoryPortraitReceipt(version: candidate)
            Button("采用这张照片") { studio.change(.adoptCandidate) }
                .buttonStyle(.borderedProminent)
                .disabled(person.portraitLocked)
                .accessibilityIdentifier("story.portraits.adopt")
            Button("放弃候选，保留原有照片", role: .destructive) { studio.change(.discardCandidate) }
                .accessibilityIdentifier("story.portraits.discard")
        }
        .disabled(busy)
    }

    @ViewBuilder private var history: some View {
        if !person.portrait.history.isEmpty || (person.referenceImagePath != nil && person.portrait.acceptedBodyID != person.bodyIdentity) {
            Divider()
            Text("形象历史").font(.title3.bold())
            if person.portrait.acceptedBodyID != person.bodyIdentity, let path = person.referenceImagePath {
                Text("先前身体 · 已停用").font(.subheadline)
                StoryPortraitPhoto(path: person.portrait.accepted?.displayPath ?? path, title: "先前身体")
                if let version = person.portrait.accepted { StoryPortraitReceipt(version: version) }
            }
            ForEach(person.portrait.history.reversed().filter { $0.id != person.activePortrait?.id }) { version in
                StoryPortraitPhoto(path: version.displayPath, title: "第 \(version.turn) 幕定妆")
                StoryPortraitReceipt(version: version)
                if version.bodyID == person.bodyIdentity {
                    Button("恢复此版本") { studio.change(.restore(version.id)) }
                        .disabled(busy || person.portraitLocked || person.portraitCandidate != nil)
                        .accessibilityIdentifier("story.portraits.restore.\(version.id.uuidString)")
                } else {
                    Text("先前身体 · 不作当前参考").font(.footnote).foregroundStyle(appearance.secondary)
                }
            }
        }
    }
}

@MainActor
private struct StoryPortraitComposer: View {
    @ObservedObject var studio: StoryPortraitStudio
    @State private var selection: PhotosPickerItem?
    @AppStorage(StoryInlineImageGuidance.sendReferenceImagesKey) private var sendReferences = true

    private var ready: Bool {
        guard studio.configured, studio.canDrawManually else { return false }
        if studio.method.usesReference && (!studio.hasReference || !sendReferences) { return false }
        return studio.method != .restyle || !studio.styling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var generateButtonTitle: String {
        let base = studio.hasReference ? "生成候选照" : "绘制定妆候选照"
        let suffix = (studio.allowFallback && !studio.person.isFirstPortraitForNewBody) ? "最多两次请求" : "一次请求"
        return "\(base) · \(suffix)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PhotosPicker(selection: $selection, matching: .images) {
                Label("从照片中选择候选照", systemImage: "photo")
            }
            .onChange(of: selection) { item in
                guard let item else { return }
                selection = nil
                studio.upload(item)
            }
            .accessibilityIdentifier("story.portraits.pick")
            Text("选图保存在本机。采用后，开启参考图的绘制请求可以把身份照发给你的生图服务。")
                .font(.footnote).foregroundStyle(.secondary)
            Divider()
            Text("生成候选照").font(.title3.bold())
            if studio.hasReference && sendReferences {
                Picker("绘制方式", selection: $studio.method) {
                    Text("重新定妆 · 不带旧照").tag(StoryPortraitMethod.redesign)
                    Text("保留长相重绘").tag(StoryPortraitMethod.retainIdentity)
                    Text("更换造型").tag(StoryPortraitMethod.restyle)
                }
                .pickerStyle(.menu)
                .onChange(of: studio.method) { _ in studio.allowFallback = false }
                .accessibilityIdentifier("story.portraits.method")
            } else if studio.hasReference {
                Text("参考图发送已关闭。开启后，还可以保留长相重绘或更换造型。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text(studio.method.usesReference ? "会发送当前身份照，供模型参考面部特征。" : "只按当前档案重新设计，不发送旧照片。")
                .font(.callout).foregroundStyle(.secondary)
            if studio.method == .restyle {
                TextField("希望改变的衣服、发型或妆容", text: $studio.styling, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
            }
            StoryPortraitPrompt(title: "预览本次人物资料与描述", prompt: studio.preview)
            if !studio.canDrawManually {
                Text("请先在人物资料中填写姓名。")
                    .font(.footnote).foregroundStyle(studio.appearance.sealAccent)
            } else if !studio.suggestedDetails.isEmpty {
                Text("可选补充：" + studio.suggestedDetails.joined(separator: "、") + "（留空也可直接绘制，后续剧情披露后会自动补全）。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !studio.configured {
                Text("尚未配置生图模型，仍可从本机选图。").font(.footnote).foregroundStyle(.secondary)
            }
            if !studio.person.isFirstPortraitForNewBody {
                Toggle(isOn: $studio.allowFallback) {
                    Text(studio.method.usesReference ? "若接口拒绝参考图，允许改用纯文字再试一次" : "若接口拒绝竖图尺寸，允许改用模型原尺寸再试一次")
                        .font(.footnote)
                }
            }
            Button(generateButtonTitle) { studio.generate() }
                .buttonStyle(.borderedProminent)
                .disabled(!ready)
                .accessibilityIdentifier("story.portraits.generate")
            if !studio.hasReference {
                Text("生成后可先预览效果，点击「采用这张照片」即设为正式定妆照。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: sendReferences) { enabled in
            if !enabled {
                studio.method = .redesign
                studio.allowFallback = false
            }
        }
    }
}

@MainActor
private struct StoryPortraitPhoto: View {
    let path: String
    let title: String
    @State private var fullImage: UIImage?

    var body: some View {
        StoryCachedLocalImageView(path: path, maxPixelSize: StoryLocalImageCache.cardPixels, alignment: .top) {
            Image(systemName: "photo").foregroundStyle(.secondary)
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .frame(maxWidth: 380)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(count: 2) { open() }
        .accessibilityLabel(title)
        .accessibilityHint("双击查看大图")
        .accessibilityAction { open() }
        .fullScreenCover(isPresented: Binding(get: { fullImage != nil }, set: { if !$0 { fullImage = nil } })) {
            if let fullImage {
                StoryFullScreenImageViewer(image: fullImage, onDismiss: { self.fullImage = nil })
            }
        }
    }

    private func open() {
        Task { @MainActor in
            let loaded = await StoryLocalImageCache.shared.loadFullImage(path: path)
            if !Task.isCancelled { fullImage = loaded }
        }
    }
}

@MainActor
private struct StoryPortraitReceipt: View {
    let version: StoryPortraitVersion
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("第 \(version.turn) 幕 · \(version.method.title)").font(.subheadline.weight(.semibold))
            if let receipt = version.referenceReceipt {
                Text(receipt.summary).font(.footnote).foregroundStyle(.secondary)
            }
            if let prompt = version.prompt {
                StoryPortraitPrompt(title: "实际提交的描述与参考用途", prompt: prompt)
            }
        }
    }
}

@MainActor
private struct StoryPortraitPrompt: View {
    let title: String
    let prompt: String
    var body: some View {
        DisclosureGroup(title) {
            Text(prompt).font(.footnote).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
        }
        .frame(minHeight: 44)
    }
}
