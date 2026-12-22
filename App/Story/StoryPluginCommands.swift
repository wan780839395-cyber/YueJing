import Foundation
import ReaderDomain
import SwiftUI

struct StoryPluginCommandRow: Codable, Equatable, Identifiable, Sendable {
    let registrationID: String
    let name: String
    let aliases: [String]
    let help: String
    let source: String
    let arguments: [String]
    var id: String { registrationID }
}

struct StoryPluginCommandResult: Decodable, Sendable {
    let pipe: String
    let isError: Bool
    let isAborted: Bool
    let errorMessage: String?
}

struct StoryPluginCommandReply: Decodable, Sendable {
    let rows: [StoryPluginCommandRow]?
    let result: StoryPluginCommandResult?
    let unavailable: Bool?
    let changed: Bool?
}

/// Only the selected row and the exact argument string go to WebKit.
/// The hearing projection stays in memory for native comparison during review.
struct StoryPluginCommandPage: Sendable {
    let document: String
    let visible: [StoryTurn]
    let rows: [StoryPluginCommandRow]
    let result: StoryPluginCommandResult?
}

struct StoryPluginCommandSelection: Sendable {
    let page: StoryPluginCommandPage
    let row: StoryPluginCommandRow
    let arguments: String
}

enum StoryPluginCommandIssue: Error {
    case unavailable, changed, busy, failed

    var message: String {
        switch self {
        case .unavailable:
            "本局扩展页还没准备好。请先在酒馆工坊启用可信扩展，回到剧场打开「本局扩展面板」，加载完成后再刷新命令。"
        case .changed:
            "对话、扩展页或注册信息已变更。请重新加载本局扩展面板并核对命令。"
        case .busy:
            "本局正在加载、生成或审阅。请等当前操作结束后再刷新。"
        case .failed:
            "没有收到有效的命令回执。请核对本局状态。"
        }
    }
}

/// This sheet never changes the story input. Any draft a plugin explicitly
/// proposes still goes through the theater's own review after dismissal.
@MainActor
struct StoryPluginCommandsSheet: View {
    let session: StorySession
    let presetID: String?
    let appearance: LibraryAppearance
    let locked: Bool

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var popups = StoryHostPopupCenter.shared
    @State private var started = false
    @State private var work: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var page: StoryPluginCommandPage?
    @State private var selected: StoryPluginCommandRow?
    @State private var review: StoryPluginCommandSelection?
    @State private var arguments = ""
    @State private var query = ""
    @State private var issue: String?

    init(session: StorySession, presetID: String?, appearance: LibraryAppearance, locked: Bool) {
        self.session = session
        self.presetID = presetID
        self.appearance = appearance
        self.locked = locked
    }

    private var identity: [String?] {
        [session.id.uuidString, session.speakerID?.uuidString, session.speakerCard?.sourceID,
         session.characterName, session.playerName, session.personaText, session.profile?.cast?.activePersona?.id.uuidString,
         session.cardPromptScope, session.displayOpening, presetID]
    }

    private var popup: Binding<StoryHostPopupRequest?> {
        Binding(get: {
            guard let item = popups.activePopup, item.sessionID == session.id, !item.presentWhenInteractive else { return nil }
            return item
        }, set: { _ in })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: session.characterName + " · " + session.playerName)
                        .font(.subheadline.weight(.medium))
                    Text("只列出本局扩展页已注册的命令。返回文字仅在这里显示，插件另行提出的草稿会在关闭后让你核对。")
                        .font(.footnote).foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
                if locked {
                    Text(StoryPluginCommandIssue.busy.message)
                } else if let issue {
                    Text(verbatim: issue).foregroundStyle(appearance.sealAccent)
                } else if let result = page?.result {
                    resultSection(result)
                } else if let page, let selected {
                    commandDetails(selected, page: page)
                } else if let page {
                    commandList(page.rows)
                }
                if work != nil {
                    ProgressView(review == nil ? "正在读取命令" : "正在等待插件回执")
                    if review != nil {
                        Text("停止会关闭本局扩展页，已保存的改动和已发出的请求无法撤回。").font(.footnote)
                    }
                    Button("停止等待", role: .destructive) { stop() }
                        .accessibilityIdentifier("story.pluginCommands.cancel")
                } else if selected == nil && !locked {
                    Button { start(nil) } label: {
                        Label("刷新命令列表", systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("story.pluginCommands.refresh")
                }
            }
            .scrollContentBackground(.hidden)
            .background(appearance.page)
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("插件命令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(work != nil)
                }
            }
            .sheet(item: popup) { request in
                StoryHostPopupModalSheet(request: request, appearance: appearance)
                    .preferredColorScheme(appearance.controlColorScheme)
                    .presentationDetents([.medium, .large])
            }
        }
        .interactiveDismissDisabled(work != nil)
        .onAppear {
            guard !started else { return }
            started = true
            if !locked { start(nil) }
        }
        .onChange(of: locked) { if $0 { stop() } }
        .onChange(of: identity) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in stop() }
        .onDisappear { if popup.wrappedValue == nil { stop() } }
    }

    @ViewBuilder private func commandList(_ rows: [StoryPluginCommandRow]) -> some View {
        if rows.isEmpty {
            Text("当前扩展页没有注册命令。可在扩展面板检查插件是否已加载及依赖是否满足。")
        } else {
            let matches = rows.filter { row in
                query.isEmpty || ([row.name, row.help, row.source] + row.aliases).contains { $0.localizedCaseInsensitiveContains(query) }
            }
            Section("已注册命令") {
                TextField("搜索名称、别名、来源或帮助", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if matches.isEmpty { Text("没有匹配的命令").foregroundStyle(appearance.secondary) }
                ForEach(matches) { row in
                    Button {
                        selected = row
                        arguments = ""
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: "/" + row.name).font(.body.monospaced().weight(.semibold))
                            if !row.source.isEmpty {
                                Text(verbatim: row.source).font(.caption).foregroundStyle(appearance.secondary)
                            }
                            if !row.help.isEmpty {
                                Text(verbatim: row.help).font(.footnote).lineLimit(2).foregroundStyle(appearance.foreground)
                            }
                        }
                    }
                }
            }
            .listRowBackground(appearance.surface)
        }
    }

    @ViewBuilder private func commandDetails(_ row: StoryPluginCommandRow, page: StoryPluginCommandPage) -> some View {
        Section("命令详情") {
            Text(verbatim: "/" + row.name).font(.headline.monospaced())
            Text(verbatim: "插件声明的来源  " + (row.source.isEmpty ? "未提供" : row.source)).font(.footnote)
            if !row.aliases.isEmpty { Text(verbatim: "别名  " + row.aliases.joined(separator: "、")) }
            if !row.help.isEmpty { Text(verbatim: row.help).textSelection(.enabled) }
            if !row.arguments.isEmpty { Text(verbatim: "参数  " + row.arguments.joined(separator: "、")) }
        }
        .listRowBackground(appearance.surface)
        if let review {
            Section("核对本次参数") {
                Text(verbatim: review.arguments.isEmpty ? "无参数" : review.arguments)
                    .font(.body.monospaced()).textSelection(.enabled)
                Text("插件可能修改本局消息、变量或设置。确认前请核对命令及参数。")
                    .font(.footnote).foregroundStyle(appearance.sealAccent)
                if work == nil {
                    Button("仅运行这一次") { start(review) }
                        .accessibilityIdentifier("story.pluginCommands.execute")
                    Button("返回修改") { self.review = nil }
                }
            }
            .listRowBackground(appearance.surface)
        } else {
            Section("只填参数，不重复输入命令名") {
                TextField("可留空", text: $arguments, axis: .vertical)
                    .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("story.pluginCommands.arguments")
                Button("核对命令和参数") {
                    review = StoryPluginCommandSelection(page: page, row: row, arguments: arguments)
                }
                .accessibilityIdentifier("story.pluginCommands.review")
                Button("返回列表") { selected = nil; arguments = "" }
            }
            .listRowBackground(appearance.surface)
        }
    }

    private func resultSection(_ result: StoryPluginCommandResult) -> some View {
        Section(result.isAborted ? "命令已中止" : (result.isError ? "命令未完成" : "命令已完成")) {
            if let error = result.errorMessage, !error.isEmpty {
                Text(verbatim: error).foregroundStyle(appearance.sealAccent).textSelection(.enabled)
            }
            Text(verbatim: result.pipe.isEmpty ? "没有返回文字" : result.pipe)
                .textSelection(.enabled).accessibilityIdentifier("story.pluginCommands.output")
        }
        .listRowBackground(appearance.surface)
    }

    private func reset() {
        selected = nil
        review = nil
        arguments = ""
        page = nil
    }

    private func stop() {
        let running = review != nil && work != nil
        operationID = nil
        work?.cancel()
        work = nil
        reset()
        issue = running ? "已停止等待。已保存的改动和发出的请求无法撤回，请核对本局状态。" : StoryPluginCommandIssue.changed.message
    }

    private func start(_ request: StoryPluginCommandSelection?) {
        guard !locked, work == nil else { return }
        if request == nil { reset() }
        issue = nil
        guard let host = StoryPersistentWebHostPool.shared.existingHost(for: session.id) else {
            reset()
            issue = StoryPluginCommandIssue.unavailable.message
            return
        }
        let attempt = UUID()
        operationID = attempt
        work = Task { @MainActor in
            defer {
                if operationID == attempt { work = nil; operationID = nil }
            }
            do {
                let response = try await host.reviewedPluginCommands(
                    session: session, presetID: presetID, selection: request
                )
                guard !Task.isCancelled, operationID == attempt else { return }
                reset()
                page = response
            } catch {
                guard !Task.isCancelled, operationID == attempt else { return }
                reset()
                issue = ((error as? StoryPluginCommandIssue) ?? .failed).message
            }
        }
    }
}
