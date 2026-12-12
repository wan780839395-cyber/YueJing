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
                SourceView(text: document.text, finding: finding)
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

    @MainActor
    private struct SourceView: UIViewRepresentable {
        let text: String
        let finding: UUID

        final class Coordinator {
            var finding: UUID
            init(_ finding: UUID) { self.finding = finding }
        }

        func makeCoordinator() -> Coordinator { Coordinator(finding) }

        func makeUIView(context: Context) -> UITextView {
            let view = UITextView()
            view.isEditable = false
            view.isSelectable = true
            view.isFindInteractionEnabled = true
            view.dataDetectorTypes = []
            view.textContainerInset = .init(top: 16, left: 12, bottom: 24, right: 12)
            view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
                for: .monospacedSystemFont(ofSize: 13, weight: .regular)
            )
            view.adjustsFontForContentSizeCategory = true
            view.textColor = .label
            view.backgroundColor = .systemBackground
            view.text = text
            return view
        }

        func updateUIView(_ view: UITextView, context: Context) {
            guard context.coordinator.finding != finding else { return }
            context.coordinator.finding = finding
            view.findInteraction?.presentFindNavigator(showingReplace: false)
        }
    }
}
