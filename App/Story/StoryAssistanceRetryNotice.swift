import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// Only active theaters observe their own outstanding failures. No history
/// scan on streaming, scrolling, or ordinary scheduler progress.
@MainActor
struct StoryAssistanceRetryNotice: View {
    let sessionID: UUID
    let service: LibraryService
    let appearance: LibraryAppearance
    @State private var failures: [StoryPendingAssistance] = []
    @State private var selection: StoryPendingAssistance?
    @State private var revision = 0

    // Keep explicit dismissals across re-entry only for this app process.
    // A new automatic failure has a distinct opaque identity.
    private static var dismissed: [UUID: [StoryTaskKind: String]] = [:]

    var body: some View {
        VStack(spacing:0) {
            if !failures.isEmpty {
                HStack(spacing:8) {
                    if failures.count == 1, let item = failures.first {
                        Button { selection = item } label: {
                            retryLabel("\(item.kind.title)未完成")
                        }
                        .accessibilityLabel("\(item.kind.title)未完成，重试")
                        .accessibilityHint("预览后再确认发送")
                        .accessibilityIdentifier("story.assistance.retry.\(item.kind.rawValue)")
                    } else {
                        Menu {
                            ForEach(failures) { item in
                                Button("重试\(item.kind.title)") { selection = item }
                                    .accessibilityIdentifier("story.assistance.retry.\(item.kind.rawValue)")
                            }
                        } label: {
                            retryLabel("人物补全、世界推演未完成")
                        }
                        .accessibilityLabel("人物补全、世界推演未完成，选择重试项")
                        .accessibilityIdentifier("story.assistance.retry.menu")
                    }
                    Spacer(minLength:0)
                    Button(action:close) {
                        Image(systemName:"xmark")
                            .frame(width:44, height:44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("关闭本次提醒")
                    .accessibilityHint("仍可在任务详情中重试")
                    .accessibilityIdentifier("story.assistance.close")
                }
                .font(.subheadline)
                .foregroundStyle(appearance.foreground)
                .tint(appearance.accent)
                .padding(.leading,12)
                .yuePaper(appearance, radius:14)
                .padding(.horizontal,12)
            }
        }
        .sheet(item:$selection, onDismiss:{ revision &+= 1 }) { item in
            StoryAssistanceRetrySheet(sessionID:sessionID, item:item)
        }
        .onReceive(NotificationCenter.default.publisher(for:LibraryService.storyAssistanceDidChange)
            .receive(on:DispatchQueue.main)) { note in
            if note.object as? UUID == sessionID { revision &+= 1 }
        }
        .task(id:revision) { await reload(revision) }
    }

    private func retryLabel(_ title: String) -> some View {
        ViewThatFits(in:.horizontal) {
            Text("\(title) · 重试").fixedSize()
            Label("辅助失败 · 重试", systemImage:"exclamationmark.circle").fixedSize()
            Label("重试", systemImage:"exclamationmark.circle")
        }
        .frame(minHeight:44)
        .contentShape(Rectangle())
    }

    private func close() {
        for failure in failures {
            Self.dismissed[sessionID, default:[:]][failure.kind] = failure.retryID
        }
        failures = []
    }

    private func reload(_ expected: Int) async {
        guard let items = try? await service.failedStoryAssistance(sessionID:sessionID),
              !Task.isCancelled, expected == revision else { return }
        let active = items.filter { item in
            guard item.kind == .people || item.kind == .world,
                  item.canRetry, let key = item.retryID else { return false }
            return Self.dismissed[sessionID]?[item.kind] != key
        }
        if failures != active { failures = active }
    }
}
