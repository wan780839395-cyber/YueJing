import Foundation
import SwiftUI
import UIKit

/// Plain text only. Defer decoding large entry points until the user actually
/// opens the source, and keep selection and search local to that one view.
@MainActor
struct StoryWorkshopSourceText: View {
    enum Source: Sendable, Equatable {
        case text(String)
        case bytes(Data)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.bytes(let a), .bytes(let b)): a == b
            case (.text(let a), .text(let b)): a.utf8.elementsEqual(b.utf8)
            default: false
            }
        }
    }

    let title: String
    let source: Source
    @State private var document: Document?
    @State private var finding = UUID()
    @State private var failed = false

    private struct Document: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        VStack(spacing: 0) {
            if let document {
                StoryLongTextView(text: document.text, monospaced: true, finding: finding)
                    .id(document.id)
            } else if failed {
                Text("无法按 UTF-8 读取原文。").foregroundStyle(.secondary).padding()
            } else {
                ProgressView("正在读取原文…")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { finding = UUID() } label: { Label("查找", systemImage: "magnifyingglass") }
                    .disabled(document == nil)
            }
        }
        .task(id: source) {
            failed = false
            document = nil
            let decoded = await Self.read(source)
            guard !Task.isCancelled else { return }
            if let decoded { document = Document(text: decoded.isEmpty ? "（空）" : decoded) }
            else { failed = true }
        }
    }

    private nonisolated static func read(_ value: Source) async -> String? {
        switch value {
        case .text(let text): return text
        case .bytes(let data): return String(data: data, encoding: .utf8)
        }
    }
}

/// Scroll text in a bounded viewport. Never measure an entire transcript or
/// minified JSON document as the ideal height of a row in a settings form.
@MainActor
struct StoryLongTextView: UIViewRepresentable {
    let text: String
    var monospaced = false
    var finding: UUID?

    final class Coordinator {
        var finding: UUID?
        var text: String?
        var monospaced: Bool?
        init(_ finding: UUID?) { self.finding = finding }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finding) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = true
        view.isFindInteractionEnabled = true
        view.dataDetectorTypes = []
        view.textContainerInset = .init(top: 16, left: 12, bottom: 24, right: 12)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "story.longText.content"
        configure(view, context.coordinator)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        configure(view, context.coordinator)
        guard context.coordinator.finding != finding else { return }
        context.coordinator.finding = finding
        if finding != nil { view.findInteraction?.presentFindNavigator(showingReplace: false) }
    }

    private func configure(_ view: UITextView, _ cache: Coordinator) {
        if cache.monospaced != monospaced {
            cache.monospaced = monospaced
            view.font = monospaced
                ? UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
                : UIFont.preferredFont(forTextStyle: .body)
        }
        if cache.text?.utf8.elementsEqual(text.utf8) != true {
            cache.text = text
            view.text = text
            view.selectedRange = NSRange(location: 0, length: 0)
        }
    }
}

/// Keep ordinary messages selectable in place. Very long passages enter
/// TextKit only when requested, even in a list comparing multiple timelines.
@MainActor
struct StorySelectablePassage: View {
    let title: String
    let text: String
    var monospaced = false

    var body: some View {
        if StoryLongTextDisclosure.needsPreview(text) {
            StoryLongTextDisclosure(title: title, text: text, monospaced: monospaced)
        } else if monospaced {
            Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled)
        } else {
            Text(verbatim: text).textSelection(.enabled)
        }
    }
}

@MainActor
struct StoryLongTextDisclosure: View {
    let title: String
    let text: String
    var monospaced = false
    @State private var showing = false

    // Keep the collapsed row small even for an unbroken line. The full source
    // remains available in the selectable viewer and is never truncated on save.
    private nonisolated static func previewPrefix(_ text: String) -> Substring { text.prefix(160) }

    nonisolated static func needsPreview(_ text: String, preserveShortLines: Bool = false) -> Bool {
        let prefix = previewPrefix(text)
        if prefix.endIndex != text.endIndex { return true }
        return !preserveShortLines && prefix.filter(\.isNewline).count >= 3
    }

    nonisolated static func excerpt(_ text: String) -> String {
        let prefix = previewPrefix(text)
        return String(prefix) + (prefix.endIndex == text.endIndex ? "" : "…")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: Self.excerpt(text))
                .font(monospaced ? .system(.footnote, design: .monospaced) : .subheadline)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            Button {
                showing = true
            } label: {
                Label("查看全文", systemImage: "doc.text.magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("查看\(title)全文")
            .accessibilityIdentifier("story.longText.open")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showing) {
            StoryLongTextSheet(title: title, text: text, monospaced: monospaced)
        }
    }
}

/// For rows whose preview already edits or selects the item, present the same
/// viewer from a separate action instead of nesting a button inside a button.
@MainActor
struct StoryLongTextSheet: View {
    let title: String
    let text: String
    var monospaced = false
    @Environment(\.dismiss) private var dismiss
    @State private var finding = UUID()

    var body: some View {
        NavigationStack {
            StoryLongTextView(text: text, monospaced: monospaced, finding: finding)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { dismiss() }
                            .accessibilityIdentifier("story.longText.done")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { finding = UUID() } label: { Label("查找", systemImage: "magnifyingglass") }
                    }
                }
        }
    }
}
