import Foundation
import ReaderDomain
import SwiftUI

@MainActor
struct StoryCinemaStudio: View {
    @Binding var settings: StoryCinemaSettings
    let appearance: LibraryAppearance
    @ObservedObject private var styles = StoryImageStyleObservableStore.shared
    @State private var showStyles = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { settings[.storyboard].enabled },
                                 set: { settings[.storyboard].enabled = $0 })) {
                Label(settings.option(.storyboard).title, systemImage: "film")
            }
            .accessibilityIdentifier("story.cinema.boardToggle")
            Button { showStyles = true } label: {
                LabeledContent {
                    Text(styles.selectedPreset.name).multilineTextAlignment(.trailing)
                } label: {
                    Label("选择画风", systemImage: "paintpalette")
                }
            }
            .disabled(!settings[.art].enabled)
            .accessibilityIdentifier("story.cinema.quickStyle")
            .sheet(isPresented: $showStyles) { StoryImageStylePickerSheet(appearance: appearance) }
            NavigationLink {
                StoryFilmArtEditor(appearance: appearance, settings: $settings)
            } label: {
                Label("美术设计", systemImage: "paintbrush.pointed")
            }
            .accessibilityIdentifier("story.cinema.artDesign")
            NavigationLink {
                StoryFilmTasteList(appearance: appearance, settings: settings)
            } label: {
                Label("我的审美偏好", systemImage: "heart")
            }
            .accessibilityIdentifier("story.cinema.taste")
        } header: {
            Text("常用")
        } footer: {
            Text(settings[.art].enabled
                 ? "分镜开关只控制选景和节奏，沿用你的配图模式和张数设置。"
                 : "美术画风已关闭。重新开启后，画风和美术设计会应用到之后的插图。")
        }
        .listRowBackground(appearance.surface)
    }
}

@MainActor
struct StoryCinemaScopeSection: View {
    let appearance: LibraryAppearance
    @AppStorage(StoryCinemaScope.modelContextKey) private var includeModelContext = false

    var body: some View {
        Section {
            StoryCinemaScopeControl(appearance: appearance)
            Toggle("主模型与专业导演也附取景原文", isOn: $includeModelContext)
                .accessibilityIdentifier("story.cinema.modelContext")
        } header: {
            Text("镜头取景")
        } footer: {
            Text("直绘按所选范围发送可见原文。打开此项后，阅境能核对来源的主模型和专业导演镜头也会把相应原文发给生图模型，可能增加输入费用。手写和预设图签保持原样。")
        }
        .listRowBackground(appearance.surface)
    }
}

@MainActor
private struct StoryFilmArtEditor: View {
    let appearance: LibraryAppearance
    @Binding var settings: StoryCinemaSettings
    @Environment(\.dismiss) private var dismiss
    @State private var art: StoryCinemaArt
    @State private var editing: StoryCinemaArt.Motif?
    @State private var failed = false

    init(appearance: LibraryAppearance, settings: Binding<StoryCinemaSettings>) {
        self.appearance = appearance
        _settings = settings
        _art = State(initialValue: settings.wrappedValue.design)
    }

    var body: some View {
        Form {
            Section {
                ForEach(StoryArtPart.allCases, id: \.rawValue) { part in
                    StoryFilmArtField(part: part, art: $art)
                }
            } header: {
                Text("按需搭配")
            } footer: {
                Text("留空即可跟随画风。相应模块关闭时会暂停对应设计。这里的设置可随美术画风预设分享。")
            }
            Section {
                ForEach(art.motifs) { item in
                    Button { editing = item } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.name).font(.headline)
                            Text(item.design).font(.footnote).foregroundStyle(appearance.secondary).lineLimit(3)
                        }
                    }
                }
                .onDelete { art.motifs.remove(atOffsets: $0) }
                Button {
                    editing = .init(name: "", design: "")
                } label: {
                    Label("添加地域或门派", systemImage: "plus")
                }
                .accessibilityIdentifier("story.cinema.addMotif")
            } header: {
                Text("地方风物")
            } footer: {
                Text("只在镜头提及对应地点、门派或已知成员时生效。仅匹配到成员时只描述服饰。")
            }
        }
        .storyToolSurface(appearance)
        .navigationTitle("美术设计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    for part in StoryArtPart.allCases {
                        art[part] = art[part].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    settings.design = art
                    if settings.design == art { dismiss() } else { failed = true }
                }
                .accessibilityIdentifier("story.cinema.saveArt")
            }
        }
        .alert("美术设计未能保存，请稍后重试", isPresented: $failed) {
            Button("知道了", role: .cancel) {}
        }
        .sheet(item: $editing) { item in
            StoryFilmMotifEditor(appearance: appearance, item: item) { updated in
                if let index = art.motifs.firstIndex(where: { $0.id == updated.id }) {
                    art.motifs[index] = updated
                } else { art.motifs.append(updated) }
            }
        }
    }
}

@MainActor
private struct StoryFilmArtField: View {
    let part: StoryArtPart
    @Binding var art: StoryCinemaArt

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(part.title).font(.subheadline.weight(.medium))
                Spacer()
                Menu {
                    ForEach(part.suggestions, id: \.self) { sample in
                        Button(sample) { art[part] = sample }
                    }
                    if !art[part].isEmpty {
                        Button("跟随画风", role: .destructive) { art[part] = "" }
                    }
                } label: {
                    Label("灵感", systemImage: "sparkles").font(.footnote)
                        .frame(minHeight: 38)
                }
                .accessibilityLabel("\(part.title)灵感")
            }
            TextField("跟随画风", text: Binding(get: { art[part] }, set: { art[part] = $0 }), axis: .vertical)
                .accessibilityLabel(part.title)
                .accessibilityIdentifier("story.cinema.art.\(part.rawValue)")
        }
        .padding(.bottom, 5)
    }
}

@MainActor
private struct StoryFilmMotifEditor: View {
    let appearance: LibraryAppearance
    @State private var item: StoryCinemaArt.Motif
    let apply: (StoryCinemaArt.Motif) -> Void
    @Environment(\.dismiss) private var dismiss

    init(appearance: LibraryAppearance, item: StoryCinemaArt.Motif,
         apply: @escaping (StoryCinemaArt.Motif) -> Void) {
        self.appearance = appearance
        _item = State(initialValue: item)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("门派或地域名", text: $item.name)
                TextField("材质、纹样或地方风貌", text: $item.design, axis: .vertical).lineLimit(3...)
            }
            .storyToolSurface(appearance)
            .navigationTitle("地方风物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        item.design = item.design.trimmingCharacters(in: .whitespacesAndNewlines)
                        apply(item)
                        dismiss()
                    }
                    .disabled(item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              item.design.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .tint(appearance.accent)
    }
}

@MainActor
private struct StoryFilmTasteList: View {
    let appearance: LibraryAppearance
    let settings: StoryCinemaSettings
    @State private var rows = StoryCinemaTaste.load()
    @State private var editing: StoryCinemaTaste?
    @State private var failed = false

    var body: some View {
        List {
            Section {
                ForEach(rows) { item in
                    HStack(spacing: 12) {
                        Button { editing = item } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.module.title).font(.subheadline.weight(.medium))
                                Text(item.text).font(.footnote).foregroundStyle(appearance.secondary).lineLimit(3)
                                if !settings[item.module].enabled {
                                    Text("对应模块已关闭").font(.caption).foregroundStyle(appearance.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.cinema.editTaste")
                        Toggle("启用偏好", isOn: Binding(get: { item.enabled }, set: { value in
                            var update = item
                            update.enabled = value
                            if !save(update) { failed = true }
                        }))
                        .labelsHidden()
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { offsets in
                    var next = rows
                    next.remove(atOffsets: offsets)
                    if !persist(next) { failed = true }
                }
                Button {
                    editing = .init(module: .camera, text: "")
                } label: {
                    Label("添加偏好", systemImage: "plus")
                }
                .accessibilityIdentifier("story.cinema.addTaste")
            } footer: {
                Text("只记住你在这里确认的偏好，适用于本机之后的插图。启用的偏好会随镜头说明发给生图模型。关闭可暂停，左滑可删除。偏好不随导演预设导出，也不会改动故事和旧图。")
            }
        }
        .storyToolSurface(appearance)
        .navigationTitle("我的审美偏好")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { item in
            let saved = rows.contains { $0.id == item.id }
            StoryFilmTasteEditor(appearance: appearance, item: item, saved: saved, save: save) {
                persist(rows.filter { $0.id != item.id })
            }
        }
        .alert("偏好未能保存", isPresented: $failed) {
            Button("知道了", role: .cancel) {}
        }
    }

    private func save(_ item: StoryCinemaTaste) -> Bool {
        var next = rows
        if let index = next.firstIndex(where: { $0.id == item.id }) {
            next[index] = item
        } else { next.append(item) }
        return persist(next)
    }

    private func persist(_ next: [StoryCinemaTaste]) -> Bool {
        do {
            try StoryCinemaTaste.save(next)
            rows = next
            return true
        } catch { return false }
    }
}

@MainActor
private struct StoryFilmTasteEditor: View {
    let appearance: LibraryAppearance
    @State private var item: StoryCinemaTaste
    let saved: Bool
    let save: (StoryCinemaTaste) -> Bool
    let remove: () -> Bool
    @State private var confirmRemoval = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    init(appearance: LibraryAppearance, item: StoryCinemaTaste, saved: Bool,
         save: @escaping (StoryCinemaTaste) -> Bool, remove: @escaping () -> Bool) {
        self.appearance = appearance
        _item = State(initialValue: item)
        self.saved = saved
        self.save = save
        self.remove = remove
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("适用环节", selection: $item.module) {
                    ForEach(StoryCinemaTaste.choices) { part in Text(part.title).tag(part) }
                }
                Section {
                    TextField("例如，喜欢透过门框或窗棂看人物", text: $item.text, axis: .vertical)
                        .lineLimit(3...)
                        .accessibilityIdentifier("story.cinema.tasteText")
                } footer: {
                    Text("保存后对相应环节生效。当前剧情和你为单张图写的修改要求优先。")
                }
                Toggle("启用偏好", isOn: $item.enabled)
                if saved {
                    Button("删除这条偏好", role: .destructive) { confirmRemoval = true }
                        .accessibilityIdentifier("story.cinema.deleteTaste")
                        .confirmationDialog("删除这条偏好？历史图片和提示词不变。", isPresented: $confirmRemoval, titleVisibility: .visible) {
                            Button("删除", role: .destructive) {
                                if remove() { dismiss() } else { failed = true }
                            }
                        }
                }
            }
            .storyToolSurface(appearance)
            .navigationTitle("审美偏好")
            .navigationBarTitleDisplayMode(.inline)
            .alert("未能更新偏好，编辑内容已保留", isPresented: $failed) {
                Button("知道了", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("story.cinema.cancelTaste")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        item.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if save(item) { dismiss() } else { failed = true }
                    }
                    .disabled(item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("story.cinema.saveTaste")
                }
            }
        }
        .tint(appearance.accent)
    }
}
