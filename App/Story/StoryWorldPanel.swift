import Combine
import Foundation
import ReaderDomain
import SwiftUI

struct StoryWorldAccess: Sendable {
    let sessionID: UUID?
    let service: LibraryService?
    let pure: Bool
    func service(for id: UUID) -> LibraryService? { sessionID == id && !pure ? service : nil }
}

private enum StoryWorldAccessKey: EnvironmentKey {
    static let defaultValue = StoryWorldAccess(sessionID:nil, service:nil, pure:true)
}
extension EnvironmentValues {
    var storyWorldAccess: StoryWorldAccess {
        get { self[StoryWorldAccessKey.self] }
        set { self[StoryWorldAccessKey.self] = newValue }
    }
}

/// Snapshot requests must also follow a changed story or turn if the view
/// survives navigation and SwiftUI keeps the existing state storage.
struct StoryWorldRefresh: Equatable {
    let sessionID: UUID
    let turn: Int
    let revision: Int
}

/// Keep the settings and the full scene out of each nested SwiftUI modifier.
/// A pushed editor can still persist changes while this panel is off screen.
@MainActor
private final class StoryWorldPanelState: ObservableObject {
    @Published var settings = StoryWorldSettings.load() {
        didSet {
            if settings != oldValue { settings.save() }
        }
    }
    @Published var scene: StoryWorldSnapshot?
}

/// The gear opens the same queue as the world page, without fetching world
/// history. Its settings owner only exists while this route is on the stack.
@MainActor
struct StoryWorldActivityPage: View {
    let sessionID: UUID
    let turn: Int
    let appearance: LibraryAppearance
    @StateObject private var state = StoryWorldPanelState()

    var body: some View {
        StoryWorldTaskList(sessionID: sessionID, turn: turn, settings: $state.settings, appearance: appearance)
    }
}

@MainActor
struct StoryWorldPanel: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    let currentSequence: Int
    @Environment(\.storyWorldAccess) private var access
    @StateObject private var state = StoryWorldPanelState()
    private var settings: StoryWorldSettings { state.settings }
    private var scene: StoryWorldSnapshot? { state.scene }
    @State private var revision = 0
    @State private var recovery: StoryWorldRecovery?
    @State private var message: String?
    @State private var previewYearbook = false
    @State private var showYearbook = false
    @State private var planTarget: StoryWorldTarget?
    @State private var editingPlan: StoryWorldTarget?
    @State private var update: Task<Void, Never>?
    @State private var isInForeground = false

    var body: some View {
        let request = StoryWorldRefresh(sessionID:sessionID, turn:currentSequence, revision:revision)
        List {
            if let service = access.service(for: sessionID) {
                if let scene { overview(scene, service:service) }
                else if message == nil { ProgressView("正在读取当前局势") }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if settings.enabled {
                    if let scene, settings.world { plans(scene, service:service) }
                    events(service)
                }
                StoryWorldQueueSection(sessionID: sessionID, turn: max(scene?.turn ?? 0, currentSequence),
                                       settings: $state.settings, appearance: appearance)
                settingsLinks
            } else {
                Section {
                    Label("本局使用纯酒馆模式", systemImage:"bubble.left.and.bubble.right")
                    Text("保留预设、插件与对话本身。需要当前局势与场外风声时，可在本局角色管理中关闭纯酒馆模式。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .storyToolSurface(appearance)
        .navigationTitle("当前局势")
        .navigationBarTitleDisplayMode(.inline)
        .tint(appearance.accent)
        .onAppear { isInForeground = true }
        .onDisappear { isInForeground = false }
        .onChange(of:settings.enabled) { _ in revision &+= 1 }
        .onChange(of:settings.world) { _ in revision &+= 1 }
        .task(id:isInForeground ? request : nil) {
            if isInForeground { await refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for:LibraryService.worldDidChange).receive(on:DispatchQueue.main)) { note in
            if (note.object as? UUID) == sessionID, isInForeground { revision &+= 1 }
        }
        .confirmationDialog("年鉴会揭晓未公开的场外事件和人物判断。", isPresented:$previewYearbook, titleVisibility:.visible) {
            Button("我想看幕后记录") { showYearbook = true }
            Button("继续保留悬念",role:.cancel) {}
        }
        .sheet(isPresented:$showYearbook) {
            if let service = access.service(for:sessionID) {
                NavigationStack {
                    StoryWorldReports(service:service, id:sessionID, yearbook:true)
                        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { showYearbook = false } } }
                }
            }
        }
        .sheet(item:$editingPlan) { target in
            if target.sessionID == sessionID, let service = access.service(for:sessionID) {
                StoryWorldPlanEditor(service:service, target:target,
                                     daysPerYear:settings.daysPerYear, daysPerMonth:settings.daysPerMonth,
                                     hoursPerDay:settings.hoursPerDay)
            }
        }
        .accessibilityIdentifier("story.world.panel")
    }

    private var settingsLinks: some View {
        Section {
            Toggle("启用局势记录与江湖风声",isOn:$state.settings.enabled)
                .accessibilityIdentifier("story.world.enabled")
            Toggle("每回合由 AI 自动核对新人物与局势",isOn:$state.settings.perTurnCastReview)
                .accessibilityIdentifier("story.world.perTurnCastReview")
            DisclosureGroup("更多设置（模型策略、日历与提取）") {
                NavigationLink {
                    StoryWorldBudget(settings:$state.settings, appearance:appearance)
                } label: { Label("请求策略与模型",systemImage:"slider.horizontal.3") }
                .accessibilityIdentifier("story.world.budget")
                NavigationLink {
                    StoryWorldPreferences(settings:$state.settings)
                } label: { Label("人物、日历与推演细调",systemImage:"person.2") }
                NavigationLink {
                    StoryWorldRules(settings:$state.settings)
                } label: { Label("复用预设场记与插件变量",systemImage:"text.badge.checkmark") }
                NavigationLink {
                    StoryWorldTransfer(settings:$state.settings)
                } label: { Label("导入与分享方案",systemImage:"square.and.arrow.up") }
                .accessibilityIdentifier("story.world.transfer")
            }
            .accessibilityIdentifier("story.world.moreSettings")
        } header: { Text("局势与后台流水线设置") }
          footer: { Text("人物、约定与江湖风声均随本局世界观和当前分支动态演变，不会套用固定世界模板。") }
    }

    private func overview(_ value: StoryWorldSnapshot, service: LibraryService) -> some View {
        Section {
            VStack(alignment:.leading,spacing:8) {
                StoryToolHeading(appearance: appearance, icon: "clock",
                                 title: value.time.isEmpty ? value.elapsed : value.time,
                                 detail: settings.enabled ? "当前分支 · " + settings.evolutionIntervalTitle : "局势记录已关闭",
                                 titleIdentifier: "story.world.time")
                if !value.location.isEmpty { Label(value.location,systemImage:"mappin.and.ellipse") }
                if !value.weather.isEmpty { Label(value.weather,systemImage:"cloud.sun") }
                if !value.present.isEmpty { Label(value.present.joined(separator:"、"),systemImage:"person.2") }
                if !value.items.isEmpty { Label(value.items.joined(separator:" · "),systemImage:"shippingbox") }
                if value.minute > 0 && !value.time.isEmpty {
                    Text("剧情跨度 · \(value.elapsed)").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical,4)
            if currentSequence > 0 && value.recorded && value.turn == currentSequence {
                Label("第 \(currentSequence) 幕局势已同步",systemImage:"checkmark.circle.fill")
                    .foregroundStyle(appearance.accent)
                    .accessibilityIdentifier("story.world.recorded")
                if !value.assists.isEmpty {
                    Text("已完成 " + value.assists.map(\.title).joined(separator:" · "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if settings.enabled, let recovery, recovery.sessionID == sessionID, recovery.turn == currentSequence {
                Button {
                    perform { try await service.store.recoverWorldScene(sessionID:sessionID, expected:recovery) }
                } label: { Label("从本幕正文同步局势",systemImage:"arrow.clockwise") }
                .disabled(update != nil)
                .accessibilityIdentifier("story.world.recover")
            }
        } header: { Text(value.recorded ? "此时此地 · 第 \(value.turn) 幕" : "此时此地") }
          footer: { Text("时间、地点与在场人物完全跟随本局正文，不写死任何世界观。") }
    }

    private func events(_ service: LibraryService) -> some View {
        Section {
            if settings.world {
                NavigationLink {
                    StoryWorldReports(service:service, id:sessionID, yearbook:false)
                } label: { Label("世界见闻与风声",systemImage:"newspaper") }
                .accessibilityIdentifier("story.world.news")
                Button { previewYearbook = true } label: { Label("幕后年鉴 · 含剧透",systemImage:"eye.slash") }
                    .accessibilityIdentifier("story.world.yearbook")
                Picker("场外推演节奏", selection: $state.settings.worldEvolutionInterval) {
                    ForEach(StoryWorldSettings.evolutionIntervalOptions, id: \.turns) { option in
                        Text(option.title).tag(option.turns)
                    }
                }
                .accessibilityIdentifier("story.world.evolutionInterval")
                Toggle("场外推演独立请求（不与人物审核混用）", isOn: $state.settings.separateWorldInference)
                    .accessibilityIdentifier("story.world.separatePipeline")
                StoryWorldAssistButton(sessionID:sessionID, kind:.world)
            }
            StoryWorldAssistButton(sessionID:sessionID, kind:.worldBook)
        } header: { Text(settings.world ? "江湖风声与场外推演" : "世界书") }
          footer: { Text("默认每 5 幕独立推演一次场外动向，避免每回合耗费 Token 或串扰人物册。") }
    }

    private func plans(_ scene: StoryWorldSnapshot, service: LibraryService) -> some View {
        Section {
            ForEach(scene.plans) { plan in
                VStack(alignment:.leading,spacing:6) {
                    Text(plan.title).font(.body.weight(.medium))
                    Text(status(of:plan, at:scene.minute))
                        .font(.footnote).foregroundStyle(.secondary)
                    if !plan.subjects.isEmpty { Text(plan.subjects.joined(separator:"、")).font(.footnote) }
                    HStack {
                        Button(plan.isRumor ? "确认已传开" : "确认已发生") {
                            finish(plan, confirmed:true, service:service)
                        }
                        .accessibilityIdentifier("story.world.confirm." + plan.id.uuidString)
                        Spacer()
                        Button(plan.isRumor ? "撤销传闻" : "撤销约定", role:.destructive) {
                            finish(plan, confirmed:false, service:service)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(update != nil || planTarget == nil)
                }
            }
            Button { editingPlan = planTarget } label: { Label("记下约定或伏笔",systemImage:"calendar.badge.plus") }
                .disabled(update != nil || planTarget == nil)
                .accessibilityIdentifier("story.world.schedule")
        } header: { Text("约定与伏笔") }
          footer: { Text("像任务清单一样记下重要约定，到期提醒，结果由你和后续剧情决定。") }
    }

    private func finish(_ plan: StoryWorldPlan, confirmed: Bool, service: LibraryService) {
        guard let target = planTarget, target.sessionID == sessionID else { return }
        perform {
            try await service.store.finishWorldEvent(sessionID:target.sessionID, plan:plan,
                                                     confirmed:confirmed, expected:target)
        }
    }

    private func status(of plan: StoryWorldPlan, at minute: Int) -> String {
        let when = plan.dueMinute <= minute ? "已到期" : "还有 \(plan.dueMinute - minute) 个剧情分钟"
        if plan.isRumor { return when + (plan.certain ? " · 传闻届时传开" : " · 待确认是否传开") }
        return when + (plan.certain ? " · 定期发生" : " · 结果未定")
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard update == nil else { return }
        update = Task { @MainActor in
            defer { update = nil }
            do {
                try Task.checkCancellation()
                try await work()
                if !Task.isCancelled { revision &+= 1 }
            } catch {
                if !Task.isCancelled { message = StoryAuxiliaryModelFailure.safeMessage(for:error) }
            }
        }
    }

    private func refresh() async {
        guard let service = access.service(for: sessionID) else { return }
        recovery = nil
        planTarget = nil
        do {
            let updated = try await service.worldSnapshot(sessionID:sessionID)
            guard !Task.isCancelled else { return }
            state.scene = updated
            message = nil
            if settings.enabled && settings.world {
                let target = try await service.store.worldPlanTarget(sessionID:sessionID, turn:currentSequence)
                guard !Task.isCancelled else { return }
                planTarget = target
            }
            guard settings.enabled, currentSequence > 0, !updated.recorded || updated.turn < currentSequence else { return }
            let target = try await service.store.worldRecoveryTarget(sessionID:sessionID, turn:currentSequence)
            if !Task.isCancelled { recovery = target }
        } catch {
            if !Task.isCancelled { message = StoryAuxiliaryModelFailure.safeMessage(for:error) }
        }
    }
}

/// The service has already separated news from spoilers. Search only the
/// immutable result of that call, never a wider journal followed by redaction.
private struct StoryWorldLog: Sendable {
    let id = UUID()
    let events: [StoryWorldEvent]

    func matching(_ query: String) async -> [StoryWorldEvent] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return events }
        var result: [StoryWorldEvent] = []
        for event in events {
            if Task.isCancelled { return [] }
            if event.text.localizedCaseInsensitiveContains(term) || event.channel.localizedCaseInsensitiveContains(term)
                || event.witnesses.contains(where: { $0.localizedCaseInsensitiveContains(term) }) {
                result.append(event)
            }
        }
        return result
    }
}

private struct StoryWorldReports: View {
    let service: LibraryService
    let id: UUID
    let yearbook: Bool
    @State private var source: StoryWorldLog?
    @State private var events = [StoryWorldEvent]()
    @State private var filter = ""
    @State private var loading = true
    @State private var message: String?
    @State private var revision = 0

    private struct Search: Equatable {
        let source: UUID?
        let filter: String
    }

    var body: some View {
        let search = Search(source:source?.id, filter:filter)
        List {
            if loading { ProgressView("翻阅记录") }
            else if let message { Text(message) }
            else if events.isEmpty {
                Text(filter.isEmpty ? "还没有传来的消息。" : "没有找到相关记录。").foregroundStyle(.secondary)
            }
            ForEach(events) { event in
                VStack(alignment:.leading,spacing:8) {
                    let origin = event.channel == event.knowledge.title ? event.channel : event.channel + " · " + event.knowledge.title
                    Text("第 \(event.turn) 幕 · \(origin)")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(verbatim:event.text).textSelection(.enabled)
                        .accessibilityIdentifier("story.world.event." + event.id.uuidString)
                    if !event.witnesses.isEmpty {
                        let label = event.knowledge == .rumor ? "相关人物" : "知情者"
                        Text(label + " · " + event.witnesses.joined(separator:"、"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical,5)
            }
        }
        .navigationTitle(yearbook ? "世界年鉴 · 上帝视角" : "世界见闻")
        .searchable(text:$filter, prompt:"查找人物、消息或来源")
        .task(id:revision) {
            do {
                let values: [StoryWorldEvent]
                if yearbook { values = try await service.worldYearbook(sessionID:id) }
                else { values = try await service.worldReports(sessionID:id) }
                guard !Task.isCancelled else { return }
                source = StoryWorldLog(events:values)
                message = nil
            } catch {
                if !Task.isCancelled { message = StoryAuxiliaryModelFailure.safeMessage(for:error); loading = false }
            }
        }
        .task(id:search) {
            guard let source else { return }
            let filtered = await source.matching(search.filter)
            guard !Task.isCancelled, source.id == self.source?.id else { return }
            events = filtered
            loading = false
        }
        .onReceive(NotificationCenter.default.publisher(for:LibraryService.worldDidChange).receive(on:DispatchQueue.main)) { note in
            guard (note.object as? UUID) == id else { return }
            source = nil
            events = []
            loading = true
            revision &+= 1
        }
    }
}

private struct StoryWorldPlanEditor: View {
    let service: LibraryService
    let target: StoryWorldTarget
    let daysPerYear, daysPerMonth, hoursPerDay: Int
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var people = ""
    @State private var channel = "约定"
    @State private var delay = "1"
    @State private var unit = "天"
    @State private var certain = false
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("约定或事件",text:$title,axis:.vertical)
                    .accessibilityIdentifier("story.world.plan.title")
                TextField("相关人物，用顿号分隔",text:$people)
                Picker("来源",selection:$channel) {
                    ForEach(["约定","邸报",StoryWorldPlan.rumorChannel,"宗门公告","传音","书信","行程","悬赏"],id:\.self) { Text($0) }
                }
                HStack {
                    TextField("经过",text:$delay).keyboardType(.numberPad)
                    Picker("之后",selection:$unit) {
                        ForEach(["分钟","小时","天","月","年"],id:\.self) { Text($0) }
                    }
                }
                Section {
                    Toggle(channel == StoryWorldPlan.rumorChannel ? "到期后传开" : "到期后确定发生",isOn:$certain)
                } footer: {
                    if channel == StoryWorldPlan.rumorChannel {
                        Text("到期自动传开，也可以关掉开关后手动确认传播时间。传开后仍是未经证实的消息。")
                    } else {
                        Text("例如开市或日食。会面、出关或需要他人选择的行动可留待剧情确认。")
                    }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            }
            .navigationTitle("新的约定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("story.world.plan.cancel")
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("记下") { save() }.disabled(saving || title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("story.world.plan.save")
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving else { return }
        guard let value = Int(delay), value >= 0 else { errorMessage = "请输入非负整数。"; return }
        var minutes = value
        let factors: [Int]
        switch unit {
        case "年": factors = [daysPerYear,hoursPerDay,60]
        case "月": factors = [daysPerMonth,hoursPerDay,60]
        case "天": factors = [hoursPerDay,60]
        case "小时": factors = [60]
        default: factors = []
        }
        for factor in factors {
            let converted = minutes.multipliedReportingOverflow(by:factor)
            guard !converted.overflow else { errorMessage = "请缩短这段时间。"; return }
            minutes = converted.partialValue
        }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await service.store.planWorldEvent(sessionID:target.sessionID, title:title, subjects:StoryPeople.names(people),
                                                       afterMinutes:minutes, certain:certain, channel:channel,
                                                       expectedTurn:target.turn, expected:target)
                dismiss()
            } catch { errorMessage = StoryAuxiliaryModelFailure.safeMessage(for:error) }
        }
    }
}
