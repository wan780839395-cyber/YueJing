import Foundation
import ReaderDomain
import SwiftUI

enum StoryDisplayReadiness {
    case loading, ready, unavailable
}

/// Keep a lightweight handle in the environment. Do not copy a transcript, run
/// display rules or compute message depths when a cell merely scrolls into view.
@MainActor
struct StoryCinemaDisplayHost {
    let sessionID: UUID
    let waiting: Bool
    let readiness: Binding<StoryDisplayReadiness>
    let fingerprint: Binding<String>
    let pipeline: Binding<StoryRegexPipeline>
    let turns: Binding<[StoryTurn]>

    // The environment value drives onChange. The binding can already have
    // changed when a gallery or preview callback reaches this older cell.
    var isReady: Bool { readiness.wrappedValue == .ready }

    func snapshot() -> StoryCinemaDisplay? {
        guard StoryInlineImageGuidance.mode() != .off else { return nil }
        return projection()
    }

    /// A manual card can be tapped during a refresh. An old snapshot made then
    /// must not become valid merely because the next load has since completed.
    func projection() -> StoryCinemaDisplay {
        let ready = isReady
        let rules = pipeline.wrappedValue
        let stamp = fingerprint.wrappedValue
        let rows = turns.wrappedValue
        let tail = rows.last?.id
        let count = rows.count
        return StoryCinemaDisplay(sessionID: sessionID, pipeline: rules, turns: rows) { [self] in
            guard ready, readiness.wrappedValue == .ready, fingerprint.wrappedValue == stamp else { return false }
            guard rules.hasDisplayDepthFilter else { return true }
            let live = turns.wrappedValue
            return live.last?.id == tail && live.count == count
        }
    }

    /// A load can start a variable read and then an off-main compilation. Join
    /// the current chain, including any replacement, without polling or sleeping.
    func forDirector(waitingOn activeTask: () -> Task<Void, Never>?) async throws -> StoryCinemaDisplay {
        while readiness.wrappedValue == .loading, let task = activeTask() {
            try Task.checkCancellation()
            await task.value
        }
        try Task.checkCancellation()
        guard readiness.wrappedValue == .ready else { throw StoryIllustrationDirector.Failure.displayChanged }
        return projection()
    }
}

private enum StoryCinemaDisplayKey: EnvironmentKey {
    static let defaultValue: StoryCinemaDisplayHost? = nil
}

extension EnvironmentValues {
    var storyCinemaDisplay: StoryCinemaDisplayHost? {
        get { self[StoryCinemaDisplayKey.self] }
        set { self[StoryCinemaDisplayKey.self] = newValue }
    }
}

@MainActor
struct StoryCinemaScopeControl: View {
    let appearance: LibraryAppearance
    @AppStorage(StoryCinemaScope.key) private var scope = StoryCinemaScope.scene

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("取景范围", systemImage: "viewfinder")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(appearance.foreground)
            StoryFittingRow(spacing: 6) {
                ForEach(StoryCinemaScope.allCases, id: \.rawValue) { option in
                    StorySettingChoice(title: option.title, selected: option == scope, appearance: appearance) {
                        guard scope != option else { return }
                        StoryHaptics.selection()
                        scope = option
                    }
                    .accessibilityIdentifier("story.cinema.scope.\(option.rawValue)")
                }
            }
            Text(scope.explanation)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// A long chapter stays in the selectable source reader, never in a scrolling card.
@MainActor
struct StoryCinemaSourceText: View {
    let title: String
    let value: String

    var body: some View {
        if StoryLongTextDisclosure.needsPreview(value) {
            StoryLongTextDisclosure(title: title, text: value)
        } else {
            Text(verbatim: value).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

@MainActor
struct StoryCinemaEvidenceView: View {
    let take: StoryCinemaTake
    let submitted: String
    let appearance: LibraryAppearance
    let disabled: Bool
    let correct: () -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                StoryCinemaEvidenceContent(take: take, submitted: submitted, appearance: appearance,
                                           disabled: disabled, correct: correct)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("本镜依据", systemImage: "film").font(.subheadline.weight(.medium))
                Text(summary).font(.caption).foregroundStyle(appearance.secondary)
            }
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityIdentifier("story.cinema.evidence")
        }
        .tint(appearance.accent)
    }

    private var summary: String {
        let kind = take.evidence?.scope.title ?? take.film?.source ?? take.action.title
        let references = take.receipt.sent == 0 ? "纯文字绘制" : "附图 \(take.receipt.sent) 张"
        return "\(kind) · \(references)"
    }
}

@MainActor
private struct StoryCinemaEvidenceContent: View {
    let take: StoryCinemaTake
    let submitted: String
    let appearance: LibraryAppearance
    let disabled: Bool
    let correct: () -> Void
    @State private var excerpt: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let evidence = take.evidence {
                if let origin = take.film?.origin {
                    Label(origin.kind.title, systemImage: "film").bold()
                }
                if let excerpt {
                    Label("取景原文", systemImage: "text.quote").font(.footnote.bold())
                    if StoryLongTextDisclosure.needsPreview(excerpt, preserveShortLines: true) {
                        StoryLongTextDisclosure(title: "本镜取景原文", text: excerpt)
                    } else {
                        Text(verbatim: excerpt)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("story.cinema.sourceExcerpt")
                    }
                }
                if !evidence.people.isEmpty {
                    Text("匹配人物").bold()
                    StoryCinemaSourceText(title: "匹配人物", value: evidence.people.joined(separator: "、"))
                }
            } else if let film = take.film {
                Label(film.source, systemImage: "film").bold()
                if !film.people.isEmpty {
                    Text("匹配人物").bold()
                    StoryCinemaSourceText(title: "匹配人物", value: film.people.joined(separator: "、"))
                }
            } else {
                Text("这张图没有单独记录取景原文，以下为当时的请求记录。")
                    .foregroundStyle(appearance.secondary)
            }
            if let film = take.film, !film.directions.isEmpty {
                DisclosureGroup("导演笔记") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let number = film.previousTurn {
                            Text(number == 0 ? "延续序幕的可见状态" : "延续第 \(number) 幕的可见状态")
                                .foregroundStyle(appearance.secondary)
                        }
                        StoryCinemaSourceText(title: "导演笔记", value: film.directions.joined(separator: "\n\n"))
                    }
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("story.cinema.filmNotes")
            }
            StoryCinemaReceiptLine(take: take, accent: appearance.secondary)
            Divider()
            Text("本图生成提示词").bold()
            StoryCinemaSourceText(title: "本图生成提示词", value: submitted)
            Button(action: correct) {
                Label("只纠正这一镜", systemImage: "pencil")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .disabled(disabled)
            .accessibilityIdentifier("story.cinema.correctShot")
            Text("写下修改要求，确认开拍后才会请求一张新图。旧版与正文都会保留。")
                .font(.caption).foregroundStyle(appearance.secondary)
        }
        .font(.footnote)
        .foregroundStyle(appearance.foreground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: submitted) {
            excerpt = nil
            guard let evidence = take.evidence else { return }
            let value = await Self.checkedExcerpt(evidence, in: submitted)
            if !Task.isCancelled { excerpt = value }
        }
    }

    private nonisolated static func checkedExcerpt(_ evidence: StoryCinemaEvidence, in submitted: String) async -> String? {
        evidence.excerpt(in: submitted)
    }
}
