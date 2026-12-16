import Foundation
import ReaderDomain
import SwiftUI

/// A route holds the reviewed installation, never a writable copy of the plugin's preferences.
struct StoryPluginSettingsTarget: Identifiable {
    let id: String
    let title: String
    let installation: UUID?

    @MainActor
    init?(_ plugin: StoryDeclarativePluginSpec, reviewed: UUID?) {
        guard reviewed == StoryDeclarativePluginSettings.installationIDs[plugin.id],
              !StoryTavernLibrary.isLibrary(plugin.id), plugin.enabled,
              plugin.scriptSource?.isEmpty == false else { return nil }
        id = plugin.id
        title = plugin.name
        installation = reviewed
    }
}

struct StoryPluginControl: Decodable, Identifiable, Equatable, Sendable {
    struct Option: Decodable, Equatable, Sendable {
        let title: String
        let disabled: Bool
    }

    enum Kind: String, Decodable, Sendable {
        case toggle, radio, select, multi, range, number, text, textarea
    }

    let id: String
    let revision: String
    let kind: Kind
    let tab: String?
    let title: String
    let note: String
    let group: String
    let scope: String?
    let disabled: Bool
    let readOnly: Bool
    let reload: Bool
    let values: [String]
    let options: [Option]
    let min: Double?
    let max: Double?
    let step: Double?

    var value: String { values.first ?? "" }
    var locked: Bool { disabled || readOnly }
    var scopeLabel: String? {
        switch scope {
        case "global": return "全局"
        case "card", "character": return "当前角色"
        case "session", "chat": return "当前故事"
        case "preset": return "当前预设"
        default: return nil
        }
    }

    struct Edit: Encodable, Sendable {
        let id: String
        let revision: String
        let values: [String]
    }
}

struct StoryPluginForm: Decodable, Sendable, Equatable {
    struct Tab: Decodable, Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        let selected: Bool
        let disabled: Bool
    }

    let tabs: [Tab]?
    let rows: [StoryPluginControl]
    let state: String
    let result: String?

    struct Request: Encodable, Sendable {
        let plugin: String
        let edit: StoryPluginControl.Edit?
    }

    var emptyMessage: String {
        switch state {
        case "unavailable": return "本局没有载入这个扩展。请核对启用状态、依赖和运行详情。"
        case "busy": return "扩展正在处理上一次操作，请稍后刷新。"
        case "missing": return "还没有找到这个扩展的设置区。脚本包可能只提供按钮或命令，完整扩展也可能仍在载入。"
        default: return "当前标签页没有可直接调整的表单。请在原版面板操作自定义控件，或切换标签后再回来。"
        }
    }
}

@MainActor
struct StoryPluginSettingsLink: View {
    let plugin: StoryDeclarativePluginSpec
    let reviewed: UUID?
    let sessionID: UUID?
    let service: LibraryService?
    let appearance: LibraryAppearance
    @State private var target: StoryPluginSettingsTarget?
    @State private var changed = false
    @State private var checking = false

    var body: some View {
        Button {
            checking = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                Text("插件设置")
                Spacer(minLength: 4)
                if checking {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(appearance.accent)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(YuePressStyle())
        .disabled(!plugin.enabled || service == nil || checking)
        .task(id: checking) {
            guard checking else { return }
            // Checking the installed source may read entire bundles. Keep that off the UI thread.
                let valid = await StoryDeclarativePluginSettings.canOpenInstalledScript(plugin)
            guard !Task.isCancelled else { return }
                target = valid ? StoryPluginSettingsTarget(plugin, reviewed: reviewed) : nil
            changed = target == nil
            checking = false
        }
        .accessibilityLabel("\(plugin.name) 插件设置")
        .accessibilityHint(plugin.enabled ? "调整内部选项或打开原版面板" : "请先核对来源并启用脚本")
        .accessibilityIdentifier("story.plugin.options.\(plugin.id)")
        .sheet(item: $target) { destination in
            StoryPluginSettingsSheet(target: destination, sessionID: sessionID, service: service, appearance: appearance)
        }
        .alert("插件已经变更", isPresented: $changed) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请重新打开插件列表，核对当前版本和启用状态。")
        }
    }
}

@MainActor
struct StoryPluginSettingsSheet: View {
    let target: StoryPluginSettingsTarget
    let sessionID: UUID?
    let service: LibraryService?
    let appearance: LibraryAppearance
    var startInOriginal = false
    var initialSection: StoryPluginPanelSection = .settings

    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var sessions: [StorySession]?
    @State private var failed = false

    var body: some View {
        if let current = sessionID ?? selected {
            StoryPersistentWebHostInteractiveSheet(
                sessionID: current, service: service, appearance: appearance,
                settingsTarget: target, startInOriginal: startInOriginal, initialSection: initialSection,
                temporary: sessionID == nil
            )
        } else {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text("选择要打开的故事。将使用这局的角色、预设和已启用的扩展，共享设置会影响其他故事。")
                            .font(.subheadline)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let sessions {
                            if sessions.isEmpty {
                                Text("开始一局故事后，就可以在这里调整插件选项。")
                            }
                            ForEach(sessions) { session in
                                Button { selected = session.id } label: {
                                    HStack(spacing: 12) {
                                        YueSeal(systemImage: "book", appearance: appearance)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(session.bookTitle).font(.headline)
                                            Text(session.roleName + " · " + session.createdAt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.footnote).foregroundStyle(appearance.secondary)
                                            if let turn = session.forkSequence {
                                                Text("第 \(turn) 幕分支").font(.caption).foregroundStyle(appearance.accent)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(appearance.accent)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .multilineTextAlignment(.leading)
                                    .padding(12)
                                    .yuePaper(appearance)
                                }
                                .buttonStyle(YuePressStyle())
                            }
                        } else if failed {
                            Text("无法读取故事，请从剧场的「扩展与状态」进入。")
                        } else {
                            ProgressView("正在读取故事…")
                        }
                    }
                    .padding(16)
                }
                .foregroundStyle(appearance.foreground)
                .background(appearance.page.ignoresSafeArea())
                .navigationTitle(target.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
                .task {
                    if let service, let list = try? await service.store.storySessions() {
                        sessions = list
                    } else { failed = true }
                }
            }
        }
    }
}

/// The sheet outlives individual SwiftUI fields and the page's async reply.
/// Never persist unfinished input or send it to a replacement document.
@MainActor
final class StoryPluginFormDrafts: ObservableObject {
    struct Field: Hashable {
        let document: String
        let id: String
        let revision: String
        let title: String

        init(document: String, row: StoryPluginControl) {
            self.document = document
            id = row.id
            revision = row.revision
            title = row.title
        }
    }

    @Published var text: [Field: String] = [:]

    func acknowledge(_ field: Field, edit: StoryPluginControl.Edit, readback: StoryPluginForm) {
        guard edit.id == field.id, edit.revision == field.revision, let value = text[field], edit.values == [value],
              readback.result == "applied" || readback.result == "unchanged",
              let row = readback.rows.first(where: { $0.id == field.id }) else { return }
        // A number field can legitimately read "1" back for "1.0".
        if row.values != edit.values {
            guard row.kind == .number || row.kind == .range,
                  let number = Double(value), number == Double(row.value) else { return }
        }
        text[field] = nil
    }
}

/// After a page or control changes, show the input for recovery without
/// rebinding it to a new control that happens to have the same label or ID.
@MainActor
struct StoryUnconfirmedPluginDrafts: View {
    @ObservedObject var drafts: StoryPluginFormDrafts
    var visible: Set<StoryPluginFormDrafts.Field> = []

    var body: some View {
        ForEach(drafts.text.keys.filter { !visible.contains($0) }.sorted { $0.title < $1.title }, id: \.self) { field in
            if let value = drafts.text[field] {
                VStack(alignment: .leading, spacing: 6) {
                    Text("未确认的草稿 · \(field.title)").font(.subheadline.weight(.semibold))
                    Text(value.isEmpty ? "（清空）" : value)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("原选项已变化或暂时无法读取。可在关闭面板前复制草稿，核对后再手动填写。")
                        .font(.footnote)
                    Button("放弃草稿") { drafts.text[field] = nil }.frame(minHeight: 44)
                }
            }
        }
    }
}

/// Refreshes are coalesced. Never cancel and replay an edit in response to its own DOM events.
@MainActor
final class StoryPluginFormModel: ObservableObject {
    let drafts = StoryPluginFormDrafts()
    private(set) var document = ""
    @Published private(set) var form: StoryPluginForm?
    @Published private(set) var saving = false
    @Published private(set) var feedback: String?
    private var active: UUID?
    private var pendingRefresh = false
    private var job: Task<Void, Never>?
    private weak var host: StoryPersistentWebHost?
    private weak var files: StoryPluginFileExport?
    private var target: StoryPluginSettingsTarget?

    func connect(sessionID: UUID, target: StoryPluginSettingsTarget, files: StoryPluginFileExport) {
        disconnect()
        guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID),
              let document = host.observePluginSettings(self, owner: files) else {
            feedback = "扩展页面已关闭，请重新打开。"
            return
        }
        self.host = host
        self.files = files
        self.target = target
        self.document = document
        refresh()
    }

    func disconnect() {
        active = nil
        job?.cancel()
        job = nil
        pendingRefresh = false
        if let files { host?.stopObservingPluginSettings(self, owner: files) }
        host = nil
        files = nil
        target = nil
        saving = false
        feedback = nil
        form = nil
    }

    func refresh() {
        if job != nil { pendingRefresh = true; return }
        exchange(nil)
    }

    func closeFeedback() {
        feedback = nil
        if form == nil { refresh() }
    }

    func stopWaiting() {
        guard saving else { return }
        job?.cancel()
    }

    func update(_ row: StoryPluginControl, field: StoryPluginFormDrafts.Field, values: [String]) {
        guard !row.locked, !saving, values != row.values else { return }
        guard document == field.document, form?.rows.contains(row) == true else {
            feedback = "这个选项已变化，请按最新设置再操作。"
            refresh()
            return
        }
        // An observational read has no side effects. Yield to the explicit user edit.
        if job != nil {
            active = nil
            job?.cancel()
            pendingRefresh = true
        }
        feedback = nil
        saving = true
        exchange(.init(id: row.id, revision: row.revision, values: values), field: field)
    }

    private func exchange(_ edit: StoryPluginControl.Edit?, field: StoryPluginFormDrafts.Field? = nil) {
        guard let host, let target, let files else { saving = false; return }
        let ticket = UUID()
        active = ticket
        job = Task { @MainActor [weak self] in
            do {
                let readback = try await host.pluginSettings(target, edit: edit, owner: files)
                try Task.checkCancellation()
                guard let self, self.active == ticket else { return }
                if self.form == nil && edit == nil { self.feedback = nil }
                if self.form != readback { self.form = readback }
                if let edit, let field {
                    self.drafts.acknowledge(field, edit: edit, readback: readback)
                    switch readback.result {
                    case "changed":
                        self.feedback = "插件已切换显示内容，原选项暂时不可见。请在原版面板确认结果。"
                    case "applied":
                        if readback.rows.first(where: { $0.id == edit.id })?.reload == true {
                            self.feedback = "插件要求重新载入。请按原版面板的说明应用。"
                        } else {
                            self.feedback = "已从页面读回新值。保存方式由插件决定，如需应用请到原版面板操作。"
                        }
                    case "stale": self.feedback = "选项已变化，已重新读取。请核对后再操作。"
                    case "unchanged": self.feedback = nil
                    default:
                        self.feedback = self.drafts.text[field] != nil
                            ? "插件未确认这次修改。草稿仍保留在本面板，请核对后再操作。"
                            : "插件未确认这次修改。请检查取值或在原版面板操作。"
                    }
                }
            } catch {
                guard let self, self.active == ticket else { return }
                self.form = nil
                self.feedback = Task.isCancelled ? "已停止等待，未自动重试。请重新读取以确认结果。"
                    : "未能确认当前设置。请等本轮操作结束后重新读取，未确认的修改不会自动重试。"
            }
            guard let self, self.active == ticket else { return }
            self.saving = false
            self.active = nil
            self.job = nil
            if self.pendingRefresh {
                self.pendingRefresh = false
                self.refresh()
            }
        }
    }
}

@MainActor
struct StoryNativePluginForm: View {
    let sessionID: UUID
    let target: StoryPluginSettingsTarget
    let files: StoryPluginFileExport
    let appearance: LibraryAppearance
    @ObservedObject var model: StoryPluginFormModel
    let openOriginal: () -> Void
    @State private var selectedTab: String?

    // Native navigation changes only the rows in this view. The document
    // keeps its actual active tab, listeners, bindings and unsaved state.
    private func tabStrip(_ tabs: [StoryPluginForm.Tab], current: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tabs) { tab in
                    let active = tab.id == current
                    Button { selectedTab = tab.id } label: {
                        Text(tab.title)
                            .font(.subheadline.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? appearance.accent : appearance.foreground)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(appearance.accent.opacity(active ? 0.12 : 0), in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .disabled(tab.disabled)
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    YueSeal(systemImage: "slider.horizontal.3", appearance: appearance, selected: true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("插件选项").font(.headline)
                        Text("与原版共用设置，作用范围由插件决定。")
                            .font(.footnote).foregroundStyle(appearance.secondary)
                    }
                    Spacer(minLength: 0)
                    Button { model.refresh() } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("重新读取插件设置")
                    .disabled(model.saving)
                }
                if model.form != nil || model.feedback != nil {
                    StoryUnconfirmedPluginDrafts(drafts: model.drafts, visible: Set((model.form?.rows ?? []).map {
                        StoryPluginFormDrafts.Field(document: model.document, row: $0)
                    }))
                }
                if let form = model.form {
                    let tabs = form.tabs ?? []
                    let current = tabs.first { $0.id == selectedTab } ?? tabs.first { $0.selected } ?? tabs.first
                    let rows = form.rows.filter { $0.tab == nil || $0.tab == current?.id }
                    if let current {
                        tabStrip(tabs, current: current.id)
                    }
                    if let current, !rows.contains(where: { $0.tab == current.id }) {
                        Text("「\(current.title)」还没有可直接调整的表单。可在原版面板打开该页，再回来读取。")
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    } else if rows.isEmpty {
                        Text(form.emptyMessage)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(16)
                            .yuePaper(appearance)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if !row.group.isEmpty && (index == 0 || row.group != rows[index - 1].group) {
                            Text(row.group)
                                .font(.subheadline.weight(.semibold)).foregroundStyle(appearance.accent)
                                .padding(.top, 6)
                        }
                        let field = StoryPluginFormDrafts.Field(document: model.document, row: row)
                        StoryNativePluginField(row: row, field: field, drafts: model.drafts, appearance: appearance) {
                            model.update(row, field: field, values: $0)
                        }
                        .disabled(model.saving || row.locked)
                    }
                } else if model.feedback == nil {
                    ProgressView("正在读取插件设置…")
                }
                Button(action: openOriginal) {
                    Label("在原版面板查看所有选项", systemImage: "rectangle.on.rectangle")
                        .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(model.saving)
                Text("这里只列出插件已加载且能识别的设置。其他页面、自定义控件、授权和单独保存请使用原版面板。")
                    .font(.footnote).foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { receipt }
        .storyKeyboardDismissible()
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .onAppear { model.connect(sessionID: sessionID, target: target, files: files) }
        .onDisappear { model.disconnect() }
        .accessibilityIdentifier("story.plugin.options.form")
    }

    @ViewBuilder private var receipt: some View {
        if model.saving || model.feedback != nil {
            HStack(spacing: 12) {
                if model.saving {
                    ProgressView()
                    Text("正在确认修改…")
                    Spacer(minLength: 0)
                    Button("停止等待") { model.stopWaiting() }.frame(minHeight: 44)
                } else if let message = model.feedback {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.closeFeedback() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("收起提示")
                }
            }
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .yuePaper(appearance, selected: true, radius: 14)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityIdentifier("story.plugin.options.receipt")
        }
    }
}

@MainActor
private struct StoryNativePluginField: View {
    let row: StoryPluginControl
    let field: StoryPluginFormDrafts.Field
    @ObservedObject var drafts: StoryPluginFormDrafts
    let appearance: LibraryAppearance
    let apply: ([String]) -> Void
    @State private var dragging: Double?
    @State private var baseRevision: String?

    private var heading: some View {
        Text(row.title).font(.body.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if row.kind == .toggle {
                Toggle(isOn: Binding(get: { row.value == "1" }, set: { apply([$0 ? "1" : "0"]) })) { heading }
                    .frame(minHeight: 44)
            } else {
                heading
                control
            }
            if !row.note.isEmpty {
                Text(row.note).font(.footnote).foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let scope = row.scopeLabel {
                Text(scope).font(.caption.weight(.medium)).foregroundStyle(appearance.accent)
            }
            if row.locked || row.reload {
                Label(row.locked ? (row.readOnly ? "只读" : "当前不可用") : "修改后需重新载入",
                      systemImage: row.locked ? "lock" : "arrow.clockwise")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
        }
        .padding(14)
        .yuePaper(appearance)
        .onChange(of: field) { _ in
            baseRevision = nil
            dragging = nil
        }
    }

    @ViewBuilder
    private var control: some View {
        switch row.kind {
        case .select:
            Menu {
                ForEach(row.options.indices, id: \.self) { index in
                    Button { apply([String(index)]) } label: {
                        if row.value == String(index) {
                            Label(row.options[index].title, systemImage: "checkmark")
                        } else {
                            Text(row.options[index].title)
                        }
                    }
                    .disabled(row.options[index].disabled)
                }
            } label: {
                HStack {
                    if let index = Int(row.value), row.options.indices.contains(index) {
                        Text(row.options[index].title)
                    } else { Text("请选择") }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44)
            }
            .accessibilityLabel(row.title)
        case .radio, .multi:
            ForEach(row.options.indices, id: \.self) { index in
                option(index)
            }
        case .range:
            if let lower = row.min, let upper = row.max, lower < upper, (upper - lower).isFinite,
               let number = Double(row.value), number.isFinite, (lower...upper).contains(number) {
                slider(bounds: lower...upper, value: number)
            } else { textEditor }
        case .number, .text, .textarea:
            textEditor
        case .toggle:
            EmptyView()
        }
    }

    private func option(_ index: Int) -> some View {
        let key = String(index)
        let selected = row.values.contains(key)
        let multiple = row.kind == .multi
        return Button {
            if multiple {
                apply(selected ? row.values.filter { $0 != key } : row.values + [key])
            } else if !selected { apply([key]) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: multiple ? (selected ? "checkmark.square.fill" : "square")
                      : (selected ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                Text(row.options[index].title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(YuePressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(row.options[index].disabled)
    }

    private var textEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(row.title, text: Binding(get: { drafts.text[field] ?? row.value }, set: {
                drafts.text[field] = $0 == row.value ? nil : $0
            }), axis: row.kind == .textarea ? .vertical : .horizontal)
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(row.title)
            if row.kind == .number || row.kind == .range {
                Text([row.min.map { "最小 \($0.formatted())" }, row.max.map { "最大 \($0.formatted())" },
                      row.step.map { "步长 \($0.formatted())" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
            if let draft = drafts.text[field] {
                HStack {
                    Button("还原") { drafts.text[field] = nil }.frame(minHeight: 44)
                    Spacer()
                    Button("应用") { apply([draft]) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func slider(bounds: ClosedRange<Double>, value: Double) -> some View {
        let binding = Binding<Double>(get: { dragging ?? value }, set: { next in
            if dragging == nil { baseRevision = row.revision }
            dragging = next
        })
        let complete: (Bool) -> Void = { editing in
            guard !editing, let next = dragging else { return }
            dragging = nil
            guard baseRevision == row.revision, value != next else { return }
            apply([String(next)])
        }
        return VStack(alignment: .leading) {
            Text((dragging ?? value).formatted()).monospacedDigit().foregroundStyle(appearance.accent)
            if let step = row.step, step > 0, step <= bounds.upperBound - bounds.lowerBound,
               Int(exactly: ((bounds.upperBound - bounds.lowerBound) / step).rounded(.up)) != nil {
                Slider(value: binding, in: bounds, step: step, onEditingChanged: complete)
                    .accessibilityLabel(row.title)
            } else {
                Slider(value: binding, in: bounds, onEditingChanged: complete)
                    .accessibilityLabel(row.title)
            }
        }
    }
}
