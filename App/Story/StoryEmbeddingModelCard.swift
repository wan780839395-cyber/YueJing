import Foundation
import ReaderDomain
import SwiftUI

@MainActor
struct StoryEmbeddingModelCard: View {
    let appearance: LibraryAppearance
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var enabled = false
    @AppStorage(StoryEmbeddingModelVault.selectionKey) private var token = ""
    @State private var selection: StoryEmbeddingApproval?
    @State private var presenting = false
    @State private var refreshID = UUID()
    @State private var notice: String?

    private var status: String {
        guard enabled else { return "向量记忆已关闭。可先保存嵌入档案。" }
        guard !token.isEmpty else { return "默认使用本机检索，检索时无需联网。" }
        if let notice { return notice }
        guard let selection, selection.id.uuidString == token else { return "正在核对检索授权…" }
        let source = selection.profile?.name ?? "跟随对话服务"
        return "\(source) · \(selection.model)\n\(StoryModelVault.displayEndpoint(selection.endpoint))\n普通直发准备时会发送本轮行动和未索引的历史回复片段，可能产生费用。"
    }

    var body: some View {
        Button { presenting = true } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("检索模型").font(.subheadline.weight(.semibold)).foregroundStyle(appearance.foreground)
                    Text(status).font(.caption).foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(appearance.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.vector.model")
        .sheet(isPresented: $presenting, onDismiss: { refreshID = UUID() }) { StoryEmbeddingSettingsSheet() }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            refreshID = UUID()
        }
        .task(id: token + refreshID.uuidString) {
            selection = nil
            notice = nil
            guard !token.isEmpty else { return }
            do {
                let snapshot = try await StoryEmbeddingModelVault.snapshot()
                guard !Task.isCancelled else { return }
                selection = snapshot.active
                if snapshot.needsReview { notice = "当前使用本机检索。模型已变化，请重新确认远程服务。" }
            } catch {
                if !Task.isCancelled { notice = "暂时无法核对授权，点此切回本机或重试。" }
            }
        }
    }
}

@MainActor
private struct StoryEmbeddingSettingsSheet: View {
    private struct Editing: Identifiable {
        let id = UUID()
        let profile: StoryEmbeddingProfile?
    }

    @Environment(\.dismiss) private var dismiss
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var enabled = false
    @State private var snapshot: StoryEmbeddingModelVault.Snapshot?
    @State private var model = ""
    @State private var editing: Editing?
    @State private var reviewing: StoryEmbeddingApproval?
    @State private var removal: StoryEmbeddingProfile?
    @State private var notice: String?
    @State private var refreshID = UUID()
    @State private var busy = false

    private var chat: StoryModelConfiguration? { snapshot?.chat }
    private var canApprove: Bool { enabled && chat?.directStorySend == true && !busy }
    private var sameService: StoryEmbeddingApproval? {
        guard let chat else { return nil }
        return try? StoryEmbeddingApproval(chat: chat, model: model.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("检索方式") {
                    Toggle("启用向量记忆", isOn: Binding(get: { enabled }, set: { value in
                        enabled = value
                        if !value { resetToLocal() }
                    }))
                    if let active = snapshot?.active, enabled {
                        Text("已授权 · \(active.profile?.name ?? "同源嵌入") · \(active.model)")
                        Text(StoryModelVault.displayEndpoint(active.endpoint)).font(.caption).textSelection(.enabled)
                    } else if snapshot?.needsReview == true {
                        Text("当前使用本机检索。原授权与已保存配置不一致，请重新确认。")
                    } else if enabled, snapshot != nil {
                        Text("当前使用本机检索")
                    }
                    Button("仅用本机并撤销远程检索授权") { resetToLocal() }
                    Text("本机检索无需嵌入服务。关闭向量记忆会撤销授权，档案仍保留。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let notice {
                    Section {
                        Text(notice).foregroundStyle(.red)
                        Button("重新读取") { refreshID = UUID() }
                    }
                }
                Section("已保存的对话主模型") {
                    if let chat {
                        Text(chat.model)
                        Text(StoryModelVault.displayEndpoint(chat.endpoint.absoluteString)).font(.caption)
                    }
                    if chat?.directStorySend != true {
                        Text("先在主模型页保存对话配置并开启直接发送，再单独授权远程检索。")
                    }
                    Text("使用已保存的配置。更新主模型或更改直接发送授权后，需重新确认。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("跟随对话服务") {
                    if let chat, chat.directStorySend, StoryEmbeddingApproval.supportsSameService(chat) {
                        TextField("嵌入模型 ID", text: $model)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if let sameService {
                            Text(StoryModelVault.displayEndpoint(sameService.endpoint)).font(.caption)
                            Button("核对同源嵌入") { reviewing = sameService }.disabled(!canApprove)
                        } else {
                            Text("请填写嵌入模型标识，不能包含空格或换行。").font(.footnote)
                        }
                    } else {
                        Text("需要支持嵌入的 HTTPS 聊天补全或文字补全服务，且已开启直接发送。")
                    }
                }
                Section("独立 HTTPS 嵌入档案") {
                    ForEach(snapshot?.profiles ?? []) { profile in
                        profileRow(profile)
                    }
                    Button("新增嵌入档案") { editing = Editing(profile: nil) }
                    Text("保存档案不会启用远程检索。修改或删除正在使用的档案会撤销它的授权。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(busy)
            .navigationTitle("检索模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy) } }
            .sheet(item: $editing, onDismiss: { refreshID = UUID() }) { item in
                StoryEmbeddingProfileEditor(previous: item.profile)
            }
            .sheet(item: $reviewing, onDismiss: { refreshID = UUID() }) { choice in
                StoryEmbeddingReview(choice: choice)
            }
            .confirmationDialog("删除这个嵌入档案和它的密钥？", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), titleVisibility: .visible, presenting: removal) { profile in
                Button("删除", role: .destructive) {
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await StoryEmbeddingModelVault.delete(profile); refreshID = UUID() }
                        catch { notice = error.localizedDescription }
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            refreshID = UUID()
        }
        .task(id: refreshID) {
            do {
                let result = try await StoryEmbeddingModelVault.snapshot()
                guard !Task.isCancelled else { return }
                snapshot = result
                notice = nil
                if let active = result.active, active.profile == nil { model = active.model }
            } catch {
                if !Task.isCancelled { snapshot = nil; notice = error.localizedDescription }
            }
        }
    }

    private func resetToLocal() {
        StoryEmbeddingModelVault.useLocal()
        snapshot = nil
        refreshID = UUID()
    }

    private func profileRow(_ profile: StoryEmbeddingProfile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(profile.name).font(.headline)
            Text("\(profile.model) · \(profile.hasKey ? "独立密钥" : "无需密钥")").font(.subheadline)
            Text(StoryModelVault.displayEndpoint(profile.endpoint)).font(.caption)
            HStack {
                Button("核对并启用") {
                    guard let chat else { return }
                    do { reviewing = try StoryEmbeddingApproval(chat: chat, model: profile.model, profile: profile) }
                    catch { notice = error.localizedDescription }
                }.disabled(!canApprove)
                Spacer()
                Button("编辑") { editing = Editing(profile: profile) }
                Button("删除", role: .destructive) { removal = profile }
            }
            .buttonStyle(.borderless)
        }
    }
}

@MainActor
private struct StoryEmbeddingReview: View {
    let choice: StoryEmbeddingApproval
    @Environment(\.dismiss) private var dismiss
    @State private var errorText: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("对话主模型") {
                    Text(choice.chatModel)
                    Text(StoryModelVault.displayEndpoint(choice.chatEndpoint)).font(.caption)
                }
                Section("每批检索的发送目标") {
                    Text(choice.model)
                    Text(StoryModelVault.displayEndpoint(choice.endpoint)).font(.callout).textSelection(.enabled)
                    if let profile = choice.profile {
                        Text(profile.hasKey ? "仅使用「\(profile.name)」的密钥。" : "无需密钥，不发送对话密钥。")
                    } else {
                        Text("使用主模型的对话凭据请求这个同源路径。")
                    }
                }
                Section("适用于所有故事的普通直接发送") {
                    Text("准备发送时，服务会收到本轮行动，以及当前分支尚未索引的非隐藏回复和旁白片段。首次可能涉及全部历史回合。Top-K 只控制召回条数。")
                    Text("每幕取已保存回复的开头 240 字以内，去掉能识别的思考和交互控件。不会套用聊天正则，原回复里写入的个人信息仍可能被发送。")
                    Text("检索发生在对话模型生成前。即使随后因上下文过长转为预览、取消或生成失败，也可能已经发送并产生费用。")
                    Text("主动预览、重试、续写和角色专属档案使用本机检索。纯酒馆模式不启用检索。")
                }
                Section {
                    if let errorText { Text(errorText).foregroundStyle(.red) }
                    Button("允许向上述地址发送这些内容") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await StoryEmbeddingModelVault.approve(choice); dismiss() }
                            catch { errorText = error.localizedDescription }
                        }
                    }
                }
            }
            .disabled(saving)
            .navigationTitle("确认远程检索").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) } }
        }
        .interactiveDismissDisabled(saving)
    }
}

@MainActor
private struct StoryEmbeddingProfileEditor: View {
    private enum KeyMode: Hashable { case keep, enter, none }
    let previous: StoryEmbeddingProfile?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var endpoint: String
    @State private var model: String
    @State private var mode: KeyMode
    @State private var key = ""
    @State private var errorText: String?
    @State private var saving = false

    init(previous: StoryEmbeddingProfile?) {
        self.previous = previous
        _name = State(initialValue: previous?.name ?? "")
        _endpoint = State(initialValue: previous?.endpoint ?? "")
        _model = State(initialValue: previous?.model ?? "")
        _mode = State(initialValue: previous.map { $0.hasKey ? KeyMode.keep : KeyMode.none } ?? KeyMode.enter)
    }

    private var address: String { endpoint.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canKeep: Bool { previous?.hasKey == true && previous?.endpoint == address }

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenAI 兼容嵌入") {
                    TextField("档案名", text: $name)
                    TextField("https://example.com/v1/embeddings", text: $endpoint, axis: .vertical)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("嵌入模型 ID", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("填写完整的 HTTPS POST 路径，以 /embeddings 结尾。地址不能含账号、密钥或查询参数。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("独立凭据") {
                    Picker("密钥", selection: $mode) {
                        if canKeep { Text("保留原密钥").tag(KeyMode.keep) }
                        Text("输入新密钥").tag(KeyMode.enter)
                        Text("无需密钥").tag(KeyMode.none)
                    }
                    .pickerStyle(.inline)
                    if mode == .enter {
                        SecureField("独立 API 密钥", text: $key)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Text("密钥仅保存在本机钥匙串。更改地址会清空待保存的密钥。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            }
            .onChange(of: address) { _ in
                key = ""
                if mode == .keep && !canKeep { mode = .enter }
            }
            .disabled(saving)
            .navigationTitle("嵌入档案").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(saving || (mode == .enter && key.isEmpty))
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        let credential: String? = mode == .keep ? nil : (mode == .none ? "" : key)
        saving = true
        Task {
            defer { saving = false }
            do {
                try await StoryEmbeddingModelVault.save(replacing: previous, name: name, endpoint: address,
                    model: model.trimmingCharacters(in: .whitespacesAndNewlines), apiKey: credential)
                key = ""
                dismiss()
            } catch { errorText = error.localizedDescription }
        }
    }
}
