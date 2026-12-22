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
    @State private var isSyncingPrologue = false
    @State private var isRescanningCast = false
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
                else if message == nil { ProgressView("正在读取当前局势").listRowBackground(appearance.surface) }
                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    }
                    .listRowBackground(appearance.surface)
                }
                if settings.enabled {
                    if let scene, settings.world { plans(scene, service:service) }
                    if settings.world { events(scene, service:service) }
                }
                StoryWorldQueueSection(sessionID: sessionID, turn: max(scene?.turn ?? 0, currentSequence),
                                       settings: $state.settings, appearance: appearance)
                settingsLinks
            } else {
                Section {
                    Label("本局使用纯酒馆模式", systemImage:"bubble.left.and.bubble.right")
                    Text("保留预设、插件与对话本身。需要当前局势与场外风声时，可在本局角色管理中关闭纯酒馆模式。")
                        .font(.callout).foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
            }
        }
        .storyToolSurface(appearance)
        .navigationTitle("世界与场记")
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
                    StoryWorldReports(service:service, id:sessionID, yearbook:true, appearance:appearance)
                        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { showYearbook = false } } }
                }
                .tint(appearance.accent)
            }
        }
        .sheet(item:$editingPlan) { target in
            if target.sessionID == sessionID, let service = access.service(for:sessionID) {
                StoryWorldPlanEditor(service:service, target:target, appearance:appearance,
                                     daysPerYear:settings.daysPerYear, daysPerMonth:settings.daysPerMonth,
                                     hoursPerDay:settings.hoursPerDay)
            }
        }
        .accessibilityIdentifier("story.world.panel")
    }

    private var settingsLinks: some View {
        Section {
            Toggle("启用世界与场记",isOn:$state.settings.enabled)
                .accessibilityIdentifier("story.world.enabled")
            if settings.enabled {
                Toggle("每回合自动核对人物与局势",isOn:$state.settings.perTurnCastReview)
                    .accessibilityIdentifier("story.world.perTurnCastReview")
            }
            DisclosureGroup("更多世界设置") {
                NavigationLink {
                    StoryWorldBudget(settings:$state.settings, appearance:appearance)
                } label: {
                    HStack {
                        Label("模型与策略",systemImage:"slider.horizontal.3")
                        Spacer()
                        Text(settings.strategy.title)
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    }
                }
                .accessibilityIdentifier("story.world.budget")
                NavigationLink {
                    StoryWorldPreferences(settings:$state.settings, appearance:appearance)
                } label: { Label("人物档案与推演规则",systemImage:"person.2") }
                NavigationLink {
                    StoryWorldTransfer(settings:$state.settings, appearance:appearance)
                } label: { Label("导入与分享方案",systemImage:"square.and.arrow.up") }
                .accessibilityIdentifier("story.world.transfer")
                if settings.enabled {
                    if settings.world {
                        StoryWorldAssistButton(sessionID:sessionID, kind:.world)
                    }
                    StoryWorldAssistButton(sessionID:sessionID, kind:.worldBook)
                }
            }
            .accessibilityIdentifier("story.world.moreSettings")
        } header: { Text("功能设置") }
          footer: { Text("人物、约定与见闻均随本局正文动态生成，不套用固定模板。") }
          .listRowBackground(appearance.surface)
    }

    private func overview(_ value: StoryWorldSnapshot, service: LibraryService) -> some View {
        Section {
            VStack(alignment:.leading,spacing:8) {
                StoryToolHeading(appearance: appearance, icon: "clock",
                                 title: value.time.isEmpty ? value.elapsed : value.time,
                                 detail: settings.enabled ? "当前分支 · " + settings.evolutionIntervalTitle : "世界记录已关闭",
                                 titleIdentifier: "story.world.time")
                if !value.location.isEmpty {
                    Label(value.location,systemImage:"mappin.and.ellipse")
                        .font(.subheadline)
                }
                if !value.weather.isEmpty {
                    Label(value.weather,systemImage:"cloud.sun")
                        .font(.subheadline)
                }
                if !value.present.isEmpty {
                    Label(value.present.joined(separator:"、"),systemImage:"person.2")
                        .font(.subheadline)
                }
                if !value.items.isEmpty {
                    Label(value.items.joined(separator:" · "),systemImage:"shippingbox")
                        .font(.subheadline)
                }
                if value.minute > 0 && !value.time.isEmpty {
                    Text("已过 \(value.elapsed)").font(.caption).foregroundStyle(appearance.secondary)
                }
            }
            .padding(.vertical,4)

            if currentSequence == 0 {
                if value.assists.contains(.people) {
                    HStack {
                        Label("序幕人物已建档",systemImage:"checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(appearance.accent)
                            .accessibilityIdentifier("story.world.recorded")
                        Spacer(minLength: 8)
                        if settings.enabled && settings.people {
                            Button {
                                rescanCast(service: service)
                            } label: {
                                HStack(spacing: 4) {
                                    if isRescanningCast {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                    Text(isRescanningCast ? "识别中…" : "重新识别")
                                }
                                .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.borderless)
                            .disabled(isRescanningCast || update != nil)
                            .accessibilityIdentifier("story.world.rescanCast")
                        }
                    }
                } else if settings.enabled && settings.people {
                    Button {
                        syncPrologue(service: service)
                    } label: {
                        HStack(spacing: 8) {
                            if isSyncingPrologue {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "person.crop.circle.badge.plus")
                            }
                            Text(isSyncingPrologue ? "正在提取序幕人物…" : "补全序幕人物")
                        }
                    }
                    .disabled(isSyncingPrologue || update != nil)
                    .accessibilityIdentifier("story.world.syncPrologue")
                }
            } else if value.recorded && value.turn == currentSequence {
                HStack {
                    Label("第 \(currentSequence) 幕已同步",systemImage:"checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.world.recorded")
                    Spacer(minLength: 8)
                    if settings.enabled && settings.people {
                        Button {
                            rescanCast(service: service)
                        } label: {
                            HStack(spacing: 4) {
                                if isRescanningCast {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(isRescanningCast ? "识别中…" : "重新识别")
                            }
                            .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .disabled(isRescanningCast || update != nil)
                        .accessibilityIdentifier("story.world.rescanCast")
                    } else if !value.assists.isEmpty {
                        Text(value.assists.map(\.title).joined(separator:" · "))
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                }
            } else if settings.enabled, let recovery, recovery.sessionID == sessionID, recovery.turn == currentSequence {
                Button {
                    perform { try await service.store.recoverWorldScene(sessionID:sessionID, expected:recovery) }
                } label: { Label("从本幕正文同步局势",systemImage:"arrow.clockwise") }
                .disabled(update != nil)
                .accessibilityIdentifier("story.world.recover")
            }
        } header: {
            Text(currentSequence == 0 ? "此时此地 · 序幕" : (value.recorded ? "此时此地 · 第 \(value.turn) 幕" : "此时此地"))
        }
        .listRowBackground(appearance.surface)
    }

    private func events(_ value: StoryWorldSnapshot?, service: LibraryService) -> some View {
        Section {
            NavigationLink {
                StoryWorldReports(service:service, id:sessionID, yearbook:false, appearance:appearance)
            } label: {
                HStack {
                    Label("世界见闻",systemImage:"newspaper")
                    Spacer()
                    if let count = value?.reports.count, count > 0 {
                        Text("\(count) 条")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    }
                }
            }
            .accessibilityIdentifier("story.world.news")
            Button { previewYearbook = true } label: {
                Label("幕后年鉴（含剧透）",systemImage:"eye.slash")
            }
            .accessibilityIdentifier("story.world.yearbook")
        } header: { Text("世界见闻与年鉴") }
        .listRowBackground(appearance.surface)
    }

    private func plans(_ scene: StoryWorldSnapshot, service: LibraryService) -> some View {
        Section {
            if scene.plans.isEmpty {
                Text("暂未记录约定或伏笔。")
                    .font(.subheadline)
                    .foregroundStyle(appearance.secondary)
            }
            ForEach(scene.plans) { plan in
                VStack(alignment:.leading,spacing:6) {
                    Text(plan.title).font(.body.weight(.medium))
                    Text(status(of:plan, at:scene.minute))
                        .font(.footnote).foregroundStyle(appearance.secondary)
                    if !plan.subjects.isEmpty {
                        Text(plan.subjects.joined(separator:"、"))
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    }
                    HStack {
                        Button(plan.isRumor ? "确认已传开" : "确认已发生") {
                            finish(plan, confirmed:true, service:service)
                        }
                        .accessibilityIdentifier("story.world.confirm." + plan.id.uuidString)
                        Spacer()
                        Button(plan.isRumor ? "撤销" : "撤销", role:.destructive) {
                            finish(plan, confirmed:false, service:service)
                        }
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .disabled(update != nil || planTarget == nil)
                }
                .padding(.vertical, 2)
            }
            Button { editingPlan = planTarget } label: { Label("记下约定或伏笔",systemImage:"calendar.badge.plus") }
                .disabled(update != nil || planTarget == nil)
                .accessibilityIdentifier("story.world.schedule")
        } header: { Text("约定与伏笔") }
        .listRowBackground(appearance.surface)
    }

    private func syncPrologue(service: LibraryService) {
        guard !isSyncingPrologue, update == nil else { return }
        isSyncingPrologue = true
        message = nil
        update = Task { @MainActor in
            defer {
                isSyncingPrologue = false
                update = nil
            }
            do {
                let ran = try await service.syncPrologueCastNow(sessionID: sessionID)
                guard !Task.isCancelled else { return }
                message = ran ? "序幕人物档案已补全，可前往人物册查看。" : "序幕已完成建档，无需重复提取。"
                revision &+= 1
            } catch {
                if !Task.isCancelled {
                    message = StoryAuxiliaryModelFailure.safeMessage(for: error)
                }
            }
        }
    }

    private func rescanCast(service: LibraryService) {
        guard !isRescanningCast, update == nil else { return }
        isRescanningCast = true
        message = nil
        update = Task { @MainActor in
            defer {
                isRescanningCast = false
                update = nil
            }
            do {
                let updated = try await service.rescanCurrentSceneCast(sessionID: sessionID)
                guard !Task.isCancelled else { return }
                message = updated > 0
                    ? "已重新识别本幕人物，新增或更新 \(updated) 位，可前往人物册查看。"
                    : "本幕人物已是最新，未发现遗漏。"
                revision &+= 1
            } catch {
                if !Task.isCancelled {
                    message = StoryAuxiliaryModelFailure.safeMessage(for: error)
                }
            }
        }
    }

    private func finish(_ plan: StoryWorldPlan, confirmed: Bool, service: LibraryService) {
        guard let target = planTarget, target.sessionID == sessionID else { return }
        perform {
            try await service.store.finishWorldEvent(sessionID:target.sessionID, plan:plan,
                                                     confirmed:confirmed, expected:target)
        }
    }

    private func status(of plan: StoryWorldPlan, at minute: Int) -> String {
        let when = plan.dueMinute <= minute ? "已到期" : "还有 \(plan.dueMinute - minute) 分钟"
        if plan.isRumor { return when + (plan.certain ? " · 届时传开" : " · 待确认") }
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
    let appearance: LibraryAppearance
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
            if loading { ProgressView("翻阅记录").listRowBackground(appearance.surface) }
            else if let message { Text(message).listRowBackground(appearance.surface) }
            else if events.isEmpty {
                Text(filter.isEmpty ? "还没有传来的消息。" : "没有找到相关记录。")
                    .foregroundStyle(appearance.secondary)
                    .listRowBackground(appearance.surface)
            }
            ForEach(events) { event in
                VStack(alignment:.leading,spacing:8) {
                    let origin = event.channel == event.knowledge.title ? event.channel : event.channel + " · " + event.knowledge.title
                    Text("第 \(event.turn) 幕 · \(origin)")
                        .font(.caption.weight(.medium)).foregroundStyle(appearance.secondary)
                    Text(verbatim:event.text).textSelection(.enabled)
                        .accessibilityIdentifier("story.world.event." + event.id.uuidString)
                    if !event.witnesses.isEmpty {
                        let label = event.knowledge == .rumor ? "相关人物" : "知情者"
                        Text(label + " · " + event.witnesses.joined(separator:"、"))
                            .font(.footnote).foregroundStyle(appearance.secondary)
                    }
                }
                .padding(.vertical,5)
                .listRowBackground(appearance.surface)
            }
        }
        .storyToolSurface(appearance)
        .navigationTitle(yearbook ? "幕后年鉴（含剧透）" : "世界见闻")
        .navigationBarTitleDisplayMode(.inline)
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
    let appearance: LibraryAppearance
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
                Section {
                    TextField("约定或事件",text:$title,axis:.vertical)
                        .accessibilityIdentifier("story.world.plan.title")
                    TextField("相关人物（顿号分隔）",text:$people)
                    Picker("来源",selection:$channel) {
                        ForEach(["约定","邸报",StoryWorldPlan.rumorChannel,"宗门公告","传音","书信","行程","悬赏"],id:\.self) { Text($0) }
                    }
                    HStack {
                        TextField("经过",text:$delay).keyboardType(.numberPad)
                        Picker("之后",selection:$unit) {
                            ForEach(["分钟","小时","天","月","年"],id:\.self) { Text($0) }
                        }
                    }
                }
                .listRowBackground(appearance.surface)
                Section {
                    Toggle(channel == StoryWorldPlan.rumorChannel ? "到期后传开" : "到期后确定发生",isOn:$certain)
                } footer: {
                    Text(channel == StoryWorldPlan.rumorChannel
                         ? "关闭后可手动决定何时传开。"
                         : "需要他人或剧情决定的事件可保持关闭。")
                }
                .listRowBackground(appearance.surface)
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(appearance.secondary) }
                        .listRowBackground(appearance.surface)
                }
            }
            .storyToolSurface(appearance)
            .tint(appearance.accent)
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
