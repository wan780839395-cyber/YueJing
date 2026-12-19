import Foundation
import ReaderDomain
import SwiftUI

struct StoryRecapTarget: Equatable, Sendable {
    let sessionID: UUID
    let turnID: UUID

    func isPresent(in sessionID: UUID, turns: [StoryTurn]) -> Bool {
        self.sessionID == sessionID && turns.contains { $0.id == turnID && !$0.isSystem && $0.messageKind != .ooc }
    }
}

struct StoryRecapIndex: Sendable {
    struct Entry: Identifiable, Sendable {
        let id: UUID
        let sequence: Int
        let speakers: String
        let summary: String?
        let prose: String
    }

    struct Match: Identifiable, Sendable {
        let entry: Entry
        let leading: String
        let hit: String
        let trailing: String
        let fromSummary: Bool
        var id: UUID { entry.id }
    }

    struct Filter: Hashable, Sendable {
        var query = ""
        var summariesOnly = false
        var latestFirst = true
    }

    let entries: [Entry]

    static func build(session: StorySession, turns: [StoryTurn], pipeline: StoryRegexPipeline) async throws -> Self {
        let transcript = try await StorySpeechQueue.transcript(session: session, turns: turns, pipeline: pipeline,
                                                              options: .init(opening: false), includeSummaries: true)
        let grouped = Dictionary(grouping: transcript.lines, by: \.source)
        var entries: [Entry] = []
        for turn in turns {
            try Task.checkCancellation()
            let lines = grouped[turn.id] ?? []
            let summary = transcript.summaries[turn.id]
            guard !lines.isEmpty || summary != nil else { continue }
            var speakers = lines.map(\.speaker)
            if summary != nil {
                let author = turn.messageKind == .narrator ? "旁白" : turn.speakerName ?? session.characterName
                if !speakers.contains(author) { speakers.append(author) }
            }
            entries.append(Entry(id: turn.id, sequence: turn.sequence, speakers: speakers.joined(separator: " · "),
                                 summary: summary, prose: lines.map(\.text).joined(separator: "\n")))
        }
        return .init(entries: entries)
    }

    func matches(_ filter: Filter) async throws -> [Match] {
        let needle = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
        var result: [Match] = []
        for entry in entries {
            try Task.checkCancellation()
            if filter.summariesOnly && entry.summary == nil { continue }
            var summary = entry.summary != nil
            var text = entry.summary ?? entry.prose
            var hit: Range<String.Index>?
            if !needle.isEmpty {
                hit = text.range(of: needle, options: options)
                if hit == nil, summary, !filter.summariesOnly,
                   let range = entry.prose.range(of: needle, options: options) {
                    text = entry.prose
                    summary = false
                    hit = range
                }
                guard hit != nil || Int(needle) == entry.sequence ||
                        entry.speakers.range(of: needle, options: options) != nil else { continue }
            }
            // Slice at grapheme boundaries around the matched words. This window
            // affects presentation only. The search always covers the full text.
            let range = hit ?? text.startIndex..<text.startIndex
            let before = text[..<range.lowerBound].suffix(26)
            let after = text[range.upperBound...].prefix(hit == nil ? 96 : 56)
            let leading = (before.startIndex == text.startIndex ? "" : "…") + String(before)
            let trailing = String(after) + (after.endIndex == text.endIndex ? "" : "…")
            result.append(Match(entry: entry, leading: leading, hit: String(text[range]),
                                trailing: trailing, fromSummary: summary))
        }
        if filter.latestFirst { result.reverse() }
        return result
    }
}

@MainActor
struct StoryRecapTimelineSheet: View {
    let appearance: LibraryAppearance
    let session: StorySession
    let turns: [StoryTurn]
    let pipeline: StoryRegexPipeline
    let regexFingerprint: String
    let onSelect: (StoryRecapTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter = StoryRecapIndex.Filter()
    @State private var index: StoryRecapIndex?
    @State private var matches: [StoryRecapIndex.Match] = []
    @State private var expanded: Set<UUID> = []
    @State private var loaded: Input?
    @State private var applied: StoryRecapIndex.Filter?

    private struct Input: Equatable {
        let session: StorySession
        let turns: [StoryTurn]
        let regex: String
    }

    private struct Search: Equatable {
        let input: Input?
        let filter: StoryRecapIndex.Filter
    }

    var body: some View {
        let input = Input(session: session, turns: turns, regex: regexFingerprint)
        NavigationStack {
            VStack(spacing: 0) {
                controls
                if loaded != input || applied == nil {
                    ProgressView("整理剧情…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if matches.isEmpty {
                    noResults
                } else {
                    results
                }
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle("剧情回顾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .searchable(text: $filter.query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜人物、剧情或幕次")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .storySheetChrome(appearance)
        .accessibilityIdentifier("story.recap.sheet")
        .task(id: input) {
            index = nil
            loaded = nil
            applied = nil
            matches = []
            expanded = []
            guard let next = try? await StoryRecapIndex.build(session: session, turns: turns, pipeline: pipeline),
                  !Task.isCancelled else { return }
            index = next
            loaded = input
        }
        .task(id: Search(input: loaded, filter: filter)) {
            guard let index, loaded == input else { return }
            let current = filter
            if applied?.query != current.query, !current.query.isEmpty {
                try? await Task.sleep(nanoseconds: 130_000_000)
            }
            guard !Task.isCancelled, let hits = try? await index.matches(current),
                  !Task.isCancelled, filter == current, loaded == input else { return }
            matches = hits
            applied = current
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Picker("显示范围", selection: $filter.summariesOnly) {
                Text("全部剧情").tag(false)
                Text("只看总结").tag(true)
            }
            .pickerStyle(.segmented)
            Button {
                StoryHaptics.selection()
                filter.latestFirst.toggle()
            } label: {
                Image(systemName: filter.latestFirst ? "arrow.down" : "arrow.up")
                    .font(.subheadline.bold())
                    .foregroundStyle(appearance.accent)
                    .frame(width: 36, height: 36)
                    .background(appearance.accentSoft, in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(YuePressStyle())
            .accessibilityLabel(filter.latestFirst ? "最新在前，切换为最早在前" : "最早在前，切换为最新在前")
        }
        .padding(.horizontal, LibraryAppearance.horizontalInset)
        .padding(.vertical, 6)
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                YueSectionTitle(title: "\(matches.count) 幕",
                                detail: filter.latestFirst ? "从最近一幕往前看" : "从第一幕往后看",
                                appearance: appearance)
                ForEach(matches) { hit in
                    card(hit)
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .id(applied)
    }

    private func card(_ hit: StoryRecapIndex.Match) -> some View {
        let full = expanded.contains(hit.id)
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                StoryHaptics.selection()
                onSelect(.init(sessionID: session.id, turnID: hit.id))
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    YueSeal(systemImage: hit.fromSummary ? "bookmark.fill" : "text.alignleft",
                            appearance: appearance, selected: full, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("第 \(hit.entry.sequence) 幕")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(appearance.accent)
                        Text(hit.entry.speakers)
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                    Spacer(minLength: 0)
                    Label("回到这里", systemImage: "arrow.up.forward")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(appearance.accent)
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(YuePressStyle())
            .accessibilityHint("关闭回顾并展开这幕正文")
            .accessibilityIdentifier("story.recap.open.\(hit.entry.sequence)")
            (Text(verbatim: hit.leading) + Text(verbatim: hit.hit).bold().foregroundColor(appearance.sealAccent)
             + Text(verbatim: hit.trailing))
                .font(.subheadline)
                .lineSpacing(5)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let summary = hit.entry.summary,
               !hit.fromSummary || hit.leading + hit.hit + hit.trailing != summary {
                DisclosureGroup("本幕总结", isExpanded: expandedBinding(hit.id)) {
                    Text(verbatim: summary)
                        .font(.subheadline)
                        .foregroundStyle(appearance.foreground)
                        .lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.top, 8)
                }
                .font(.footnote.weight(.semibold))
            }
        }
        .padding(15)
        .yuePaper(appearance, selected: full, radius: 16)
    }

    private func expandedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { open in
            if open { expanded.insert(id) } else { expanded.remove(id) }
        })
    }

    private var noResults: some View {
        VStack(spacing: 14) {
            YueSeal(systemImage: "book.closed", appearance: appearance, size: 52)
            Text(filter.query.isEmpty ? (filter.summariesOnly ? "还没有剧情总结" : "还没有可回顾的剧情") : "没找到这一段")
                .font(.headline)
                .foregroundStyle(appearance.foreground)
            if filter.summariesOnly || !filter.query.isEmpty {
                Button("查看全部剧情") { filter.summariesOnly = false; filter.query = "" }
                    .buttonStyle(.bordered)
            } else {
                Text("写下第一幕之后，可以在这里找回人物和对白。")
                    .font(.subheadline)
                    .foregroundStyle(appearance.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
