import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct StoryCinemaSettingsButton: View {
    let appearance: LibraryAppearance
    @Environment(\.storyCurrentSessionID) private var sessionID
    @State private var open = false

    var body: some View {
        Button {
            StoryHaptics.selection()
            open = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "film")
                    .font(.title3).foregroundStyle(appearance.accent)
                    .frame(width: 40, height: 40)
                    .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("AI 电影导演").font(.subheadline.weight(.semibold)).foregroundStyle(appearance.foreground)
                    Text("分镜、摄影、画风、场记与预设分享").font(.caption).foregroundStyle(appearance.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(appearance.secondary)
            }
            .padding(12)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.cinema.settings")
        .sheet(isPresented: $open) {
            StoryCinemaSettingsSheet(appearance: appearance, sessionID: sessionID)
        }
    }
}

private extension StoryCinemaModule {
    var symbol: String {
        switch self {
        case .storyboard: "film"
        case .camera: "camera.viewfinder"
        case .art: "paintpalette"
        case .lighting: "sun.max"
        case .identity: "person.crop.square"
        case .performance: "theatermasks"
        case .scene: "building.columns"
        case .continuity: "clock.arrow.circlepath"
        case .references: "photo.on.rectangle"
        }
    }
    var explanation: String {
        switch self {
        case .storyboard: "先找值得留住的瞬间，再决定怎么拍。连续分镜会尽量讲出动作前后的变化，数量沿用每幕上限。"
        case .camera: "镜头可远可近，也能留白、背对人物或只拍环境。画幅会写入生图说明，支持尺寸参数的接口还会收到对应尺寸。"
        case .art: "只决定画面质感。镜头、光源和人物姿态由其他设置决定。选择参考图片画风时，可在本局画廊指定样例或为单次重拍附图。"
        case .lighting: "光源和色调跟着天候、环境和心境改变。可以为整部故事定下一种灯光语言。"
        case .identity: "插图按当时的身份取定妆照。换装、变老、白发和伤势通过文字描述，不因此重新定妆。此项仅控制插图中的人物档案。"
        case .performance: "按已知性格、习惯、经历、关系和现场情绪，在本地选择姿态、目光和距离。只把可见的表演建议交给模型。"
        case .scene: "为本局常去的地点记下建筑、布局、地域特色和关键道具。只在本镜头提到地点或别名时使用对应档案。"
        case .continuity: "根据分支、候选和镜头位置取状态。启用场记后，智能同场和本幕至此还可延续上一幕相同人物的站位、持物和伤势。明确转场时停止沿用。"
        case .references: "长按插图选「再拍一条」，每张附图都能指定用途。关闭后不附图。发送权限仍由外层的参考图开关控制。"
        }
    }
}

@MainActor
struct StoryCinemaSettingsSheet: View {
    let appearance: LibraryAppearance
    let sessionID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var settings = StoryCinemaSettings.load()
    @ObservedObject private var styles = StoryImageStyleObservableStore.shared
    @State private var message: String?
    @State private var promptLanguage = StoryInlineImageGuidance.promptLanguage()
    @State private var sendReferences = StoryInlineImageGuidance.sendReferenceImages()
    @State private var showStyles = false

    // The editor also flushes an in-progress note while its sheet is being dismissed.
    // Persist that write even when the parent list will never render another frame.
    private var editorSettings: Binding<StoryCinemaSettings> {
        Binding(get: { settings }, set: { updated in
            do {
                try updated.save()
                settings = updated
                message = nil
            } catch {
                message = "设置未能保存，请稍后重试。"
            }
        })
    }

    private func moduleRow(_ module: StoryCinemaModule) -> some View {
        NavigationLink {
            StoryCinemaRuleEditor(module: module, settings: editorSettings, appearance: appearance, sessionID: sessionID)
        } label: {
            HStack(spacing: 12) {
                StorySettingIcon(name: module.symbol, appearance: appearance)
                VStack(alignment: .leading, spacing: 3) {
                    Text(module.title).font(.body.weight(.medium))
                    Text(value(module)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
        }
        .accessibilityIdentifier("story.cinema.module.\(module.rawValue)")
    }

    private func value(_ module: StoryCinemaModule) -> String {
        guard settings[module].enabled else { return "已关闭" }
        switch module {
        case .art: return styles.selectedPreset.name
        case .camera: return settings.option(module).title + " · " + settings.ratio.title
        case .storyboard: return settings.option(module).title + " · " + settings.pace.title
        default: return settings.option(module).title
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    StoryToolHeading(appearance: appearance, icon: "film",
                                     title: promptLanguage.title + " · " + value(.art),
                                     detail: "画幅 · \(settings.ratio.title)\n参考图 · \(sendReferences ? "自动绑定定妆照" : "仅文字")")
                        .accessibilityIdentifier("story.cinema.summary")
                }
                .listRowBackground(appearance.surface)
                Section {
                    Picker("生图提示词语言", selection: $promptLanguage) {
                        ForEach(StoryIllustrationPromptLanguage.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .onChange(of: promptLanguage) { value in
                        StoryInlineImageGuidance.setPromptLanguage(value)
                    }
                    .accessibilityIdentifier("story.cinema.language")

                    Picker("画面比例", selection: editorSettings.ratio) {
                        ForEach(StoryCinemaRatio.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .accessibilityIdentifier("story.cinema.ratio")

                    Button {
                        showStyles = true
                    } label: {
                        LabeledContent("默认画风", value: styles.selectedPreset.name)
                    }
                    .foregroundStyle(appearance.foreground)
                    .accessibilityIdentifier("story.cinema.stylePicker")

                    Toggle("自动附带角色定妆参考图", isOn: $sendReferences)
                        .onChange(of: sendReferences) { value in
                            StoryInlineImageGuidance.setSendReferenceImages(value)
                        }
                        .accessibilityIdentifier("story.cinema.sendRefs")
                } header: {
                    Text("核心画质与语言")
                } footer: {
                    Text("人物镜头与意境空镜由 AI 导演按正文氛围自动判断；人物入画时会自动按原文姓名绑定对应定妆参考图。")
                }
                .listRowBackground(appearance.surface)

                StoryCinemaScopeSection(appearance: appearance)

                Section {
                    moduleRow(.storyboard)
                    moduleRow(.art)
                    DisclosureGroup("更多细调（一般无需修改）") {
                        StoryCinemaStudio(settings: editorSettings, appearance: appearance)
                        ForEach(StoryCinemaModule.allCases.filter { $0 != .storyboard && $0 != .art }) { module in
                            moduleRow(module)
                        }
                    }
                    .accessibilityIdentifier("story.cinema.advanced")
                } header: {
                    Text("分镜与画风")
                } footer: {
                    Text("这些设置用于之后的配图，现有插画和人物定妆照保持原样。")
                }
                .listRowBackground(appearance.surface)

                Section {
                    NavigationLink {
                        StoryCinemaTransferView(appearance: appearance) {
                            styles.reload()
                            settings = StoryCinemaSettings.load()
                        }
                    } label: {
                        Label("导入与导出导演预设", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("story.cinema.transfer")
                }
                .listRowBackground(appearance.surface)
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            .storyToolSurface(appearance)
            .navigationTitle("AI 电影导演")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("story.cinema.done")
                }
            }
        }
        .storySheetChrome(appearance)
        .sheet(isPresented: $showStyles) {
            StoryImageStylePickerSheet(appearance: appearance)
        }
    }
}

@MainActor
private struct StoryCinemaRuleEditor: View {
    let module: StoryCinemaModule
    @Binding var settings: StoryCinemaSettings
    let appearance: LibraryAppearance
    let sessionID: UUID?
    @Environment(\.storyWorldGenre) private var genre
    @ObservedObject private var styles = StoryImageStyleObservableStore.shared
    @State private var showStyles = false
    @State private var showPeople = false
    @State private var showGallery = false
    @State private var note = ""

    private var rule: Binding<StoryCinemaRule> {
        Binding(get: { settings[module] }, set: { settings[module] = $0 })
    }

    var body: some View {
        Form {
            Section {
                Toggle("启用\(module.title)", isOn: rule.enabled)
                    .accessibilityIdentifier("story.cinema.module.enabled")
            } footer: {
                Text(module.explanation)
            }
            if settings[module].enabled {
                if module.options.count > 1 {
                    Section {
                        Picker(module.title, selection: rule.optionID) {
                            ForEach(module.options) { option in Text(option.title).tag(option.id) }
                        }
                        .pickerStyle(.inline)
                    }
                }
                controls
                Section {
                    TextField("写下你希望导演遵循的规则", text: $note, axis: .vertical)
                        .lineLimit(3...12)
                        .accessibilityIdentifier("story.cinema.note")
                } header: {
                    Text("自定义\(module.title)")
                } footer: {
                    Text("随镜头提供给所选模型。不会改写原文、输出格式或开启额外请求。")
                }
            }
        }
        .storyToolSurface(appearance)
        .navigationTitle(module.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { note = settings[module].note }
        .onDisappear {
            if settings[module].note != note { settings[module].note = note }
        }
        .sheet(isPresented: $showStyles) { StoryImageStylePickerSheet(appearance: appearance) }
        .sheet(isPresented: $showGallery) {
            if let sessionID {
                StoryImageGallerySheet(sessionID: sessionID, appearance: appearance, defaultWorldGenre: genre)
            }
        }
        .sheet(isPresented: $showPeople) {
            if let sessionID {
                StoryCharacterVisualManagerSheet(sessionID: sessionID, protagonistName: nil, appearance: appearance,
                                                seedPrompt: "", defaultWorldGenre: genre)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch module {
        case .storyboard:
            Picker("插图频率", selection: $settings.pace) {
                ForEach(StoryCinemaPace.allCases, id: \.self) { item in Text(item.title).tag(item) }
            }
        case .camera:
            Picker("画面比例", selection: $settings.ratio) {
                ForEach(StoryCinemaRatio.allCases, id: \.self) { item in Text(item.title).tag(item) }
            }
        case .art:
            Button { showStyles = true } label: {
                LabeledContent("选择画风", value: styles.selectedPreset.name)
            }
        case .identity:
            if sessionID != nil {
                Button("管理人物档案与定妆照") { showPeople = true }
            } else { Text("进入故事后可查看本局角色。").foregroundStyle(.secondary) }
        case .scene:
            if let sessionID {
                NavigationLink("本局地点档案") { StoryCinemaLocations(sessionID: sessionID) }
            } else { Text("进入故事后可建立本局地点档案。").foregroundStyle(.secondary) }
        case .references:
            if sessionID != nil {
                Section {
                    Button("在本局画廊选择画风参考") { showGallery = true }
                } footer: {
                    Text("在插图详情中选定图片，再把美术画风切到「参考图片画风」。每次重拍可另选临时样例。")
                }
            }
            Section("可单独指定的用途") {
                ForEach(StoryCinemaReferencePurpose.allCases, id: \.self) { item in
                    Label(item.title, systemImage: "photo")
                }
            }
        default: EmptyView()
        }
    }
}

@MainActor
private struct StoryCinemaLocations: View {
    let sessionID: UUID
    @Environment(\.storyWorldAccess) private var access
    @State private var catalog: StoryCinemaLocationList?
    @State private var editor: StoryCinemaLocation?
    @State private var message: String?
    @State private var removing = false

    var body: some View {
        List {
            if let message {
                Text(message).foregroundStyle(.secondary)
                Button("重新读取") { Task { await reload() } }
            }
            if let catalog, catalog.sessionID == sessionID {
                Button {
                    editor = .init(name: catalog.suggestedName, turn: catalog.turn)
                } label: {
                    Label("添加地点", systemImage: "plus")
                }
                ForEach(catalog.locations) { location in
                    row(location, in: catalog)
                }
            } else if message == nil {
                ProgressView("正在读取本局地点…")
            }
        }
        .disabled(removing)
        .navigationTitle("地点档案")
        .task(id: sessionID) { await reload() }
        .sheet(item: $editor) { location in
            if let catalog, catalog.sessionID == sessionID {
                StoryCinemaLocationEditor(location, through: catalog.turn) { value in
                    guard let store else { throw StoryTurnError.unavailableSession }
                    try await store.saveCinemaLocation(value, in: catalog)
                    await reload()
                }
            }
        }
    }

    private var store: LibraryStore? {
        access.sessionID == sessionID ? access.service?.store : nil
    }

    private func row(_ location: StoryCinemaLocation, in catalog: StoryCinemaLocationList) -> some View {
        Button {
            var revision = location
            revision.turn = catalog.turn
            editor = revision
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(location.name).font(.headline)
                Text(location.features).font(.subheadline).lineLimit(3).foregroundStyle(.secondary)
                Text(location.turn == 0 ? "自开场生效" : "自第 \(location.turn) 幕生效")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("移除", role: .destructive) {
                guard let store else { return }
                removing = true
                Task {
                    defer { removing = false }
                    do {
                        try await store.saveCinemaLocation(location, in: catalog, removing: true)
                        await reload()
                    } catch {
                        message = "剧情或地点已更新，未移除。请重新读取后核对。"
                    }
                }
            }
        }
    }

    private func reload() async {
        do {
            guard let store else { throw StoryTurnError.unavailableSession }
            let fresh = try await store.cinemaLocations(sessionID: sessionID)
            guard !Task.isCancelled else { return }
            catalog = fresh
            message = nil
        } catch {
            guard !Task.isCancelled else { return }
            catalog = nil
            message = "暂时无法读取本局地点。"
        }
    }
}

@MainActor
private struct StoryCinemaLocationEditor: View {
    @State private var entry: StoryCinemaLocation
    @State private var aliases: String
    @State private var saving = false
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss
    let turn: Int
    let save: @MainActor (StoryCinemaLocation) async throws -> Void

    init(_ entry: StoryCinemaLocation, through turn: Int, save: @escaping @MainActor (StoryCinemaLocation) async throws -> Void) {
        _entry = State(initialValue: entry)
        _aliases = State(initialValue: entry.aliases.joined(separator: "、"))
        self.turn = turn
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("地点名称", text: $entry.name)
                TextField("别名，用顿号分隔", text: $aliases)
                TextField("建筑、布局、环境、道具与独特印记", text: $entry.features, axis: .vertical)
                    .lineLimit(3...12)
                Section {
                    LabeledContent("生效幕次") {
                        TextField("0", value: $entry.turn, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text("开场为 0，可填写 0 至 \(turn)。重拍更早的镜头时会读取当时的版本。")
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .disabled(saving)
            .navigationTitle("场景美术")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        entry.aliases = aliases.components(separatedBy: CharacterSet(charactersIn: "、,，\n"))
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                try await save(entry)
                                dismiss()
                            } catch StoryTurnError.staleCount {
                                message = "剧情或地点已更新，未保存。请复制修改内容，返回重新读取后再编辑。"
                            } catch {
                                message = "地点未保存，请稍后重试。"
                            }
                        }
                    }
                    .disabled(saving || !(0...turn).contains(entry.turn) || entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || entry.features.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }
}
