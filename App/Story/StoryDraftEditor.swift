import SwiftUI
import UIKit

/// Keep UIKit's selected range in UTF-16. Only replace the actual selection
/// and leave an empty pair ready for typing between the delimiters.
struct StoryDraftInsertion: Equatable {
    let replacement: String
    let after: NSRange

    init?(text: String, selection: NSRange, opening: String, closing: String) {
        // UIKit hands us UTF-16 offsets. A zero-length Foundation range can
        // otherwise land between a pair of surrogates or inside a grapheme.
        let units = text.utf16
        guard selection.location >= 0, selection.length >= 0, selection.location != NSNotFound,
              let left = units.index(units.startIndex, offsetBy: selection.location, limitedBy: units.endIndex),
              let right = units.index(left, offsetBy: selection.length, limitedBy: units.endIndex),
              let start = String.Index(left, within: text),
              let end = String.Index(right, within: text) else { return nil }
        let selected = String(text[start..<end])
        replacement = opening + selected + closing
        after = NSRange(location: selection.location + opening.utf16.count, length: selection.length)
    }
}

@MainActor
private final class StoryDraftCursor: NSObject, ObservableObject, UITextViewDelegate {
    weak var editor: UITextView?
    let draft: StoryActionDraftStore
    let sessionID: UUID

    init(draft: StoryActionDraftStore, sessionID: UUID) {
        self.draft = draft
        self.sessionID = sessionID
    }

    func textViewDidChange(_ view: UITextView) {
        guard view === editor, draft.isEditing(sessionID), view.markedTextRange == nil else { return }
        if !draft.text.utf8.elementsEqual(view.text.utf8) { draft.text = view.text }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        textViewDidChange(textView)
    }

    func insert(_ opening: String, _ closing: String = "") {
        guard draft.isEditing(sessionID), let editor, editor.isEditable else { return }
        if editor.markedTextRange != nil { editor.unmarkText() }
        guard let edit = StoryDraftInsertion(text: editor.text, selection: editor.selectedRange,
                                             opening: opening, closing: closing) else { return }
        editor.becomeFirstResponder()
        editor.insertText(edit.replacement)
        editor.selectedRange = edit.after
        editor.scrollRangeToVisible(edit.after)
        textViewDidChange(editor)
        StoryHaptics.selection()
    }

    func finish() {
        guard let editor else { return }
        editor.unmarkText()
        textViewDidChange(editor)
        editor.resignFirstResponder()
    }
}

@MainActor
private struct StoryDraftTextView: UIViewRepresentable {
    @ObservedObject var draft: StoryActionDraftStore
    let cursor: StoryDraftCursor
    let style: StoryResolvedStyle
    let isEditable: Bool

    func makeUIView(context: Context) -> UITextView {
        let editor = UITextView()
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainerInset = UIEdgeInsets(top: 18, left: 10, bottom: 22, right: 10)
        editor.backgroundColor = .clear
        editor.keyboardDismissMode = .interactive
        editor.accessibilityIdentifier = "story.action.longText"
        editor.accessibilityLabel = "本幕草稿"
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        editor.text = draft.text
        editor.selectedRange = NSRange(location: draft.text.utf16.count, length: 0)
        editor.delegate = cursor
        cursor.editor = editor
        return editor
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.isEditable = isEditable && draft.isEditing(cursor.sessionID)
        view.textColor = UIColor(style.foreground)
        view.tintColor = UIColor(style.accent)
        guard view.markedTextRange == nil, draft.isEditing(cursor.sessionID),
              !view.text.utf8.elementsEqual(draft.text.utf8) else { return }
        view.text = draft.text
    }

    static func dismantleUIView(_ view: UITextView, coordinator: ()) {
        view.resignFirstResponder()
        view.delegate = nil
    }
}

@MainActor
struct StoryDraftEditor: View {
    private let sessionID: UUID
    private let style: StoryResolvedStyle
    private let speaker: String
    private let busy: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var draft: StoryActionDraftStore
    @StateObject private var cursor: StoryDraftCursor

    init(draft: StoryActionDraftStore, sessionID: UUID, style: StoryResolvedStyle, speaker: String, busy: Bool) {
        self.draft = draft
        self.sessionID = sessionID
        self.style = style
        self.speaker = speaker
        self.busy = busy
        _cursor = StateObject(wrappedValue: StoryDraftCursor(draft: draft, sessionID: sessionID))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("本局暂存，重启后清空")
                    Spacer()
                    Text("\(draft.text.count) 字").monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(style.secondary)
                .padding(.horizontal, 20)

                StoryDraftTextView(draft: draft, cursor: cursor, style: style, isEditable: !busy)
                    .background(style.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(style.edge, lineWidth: 0.7)
                            .allowsHitTesting(false)
                    }
                    .padding(.horizontal, 12)
                tools
            }
            .padding(.vertical, 8)
            .background(style.pageBackground.ignoresSafeArea())
            .navigationTitle("本幕草稿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("收起") {
                        cursor.finish()
                        dismiss()
                    }
                    .accessibilityHint("保留草稿，回到剧场")
                }
            }
            .tint(style.accent)
        }
        .preferredColorScheme(style.isDark ? .dark : .light)
        .task {
            await Task.yield()
            guard !Task.isCancelled, !busy, draft.isEditing(sessionID) else { return }
            cursor.editor?.becomeFirstResponder()
        }
        .onDisappear { cursor.finish() }
    }

    private var tools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                insertButton("“ 对白 ”", opening: "“", closing: "”")
                insertButton("＊ 动作 ＊", opening: "*", closing: "*")
                insertButton("换段", opening: "\n\n")
                if !speaker.isEmpty {
                    insertButton("@\(speaker)", opening: "@\(speaker) ")
                }
                insertButton("（内心）", opening: "（", closing: "）")
            }
            .padding(.horizontal, 14)
        }
        .disabled(busy)
    }

    private func insertButton(_ label: String, opening: String, closing: String = "") -> some View {
        Button {
            cursor.insert(opening, closing)
        } label: {
            Text(verbatim: label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(style.accent)
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .background(style.accentSoft, in: Capsule())
                .frame(minHeight: 44)
        }
        .buttonStyle(YuePressStyle())
        .accessibilityHint(closing.isEmpty ? "插入到光标处" : "包住选中的文字，或插入到光标处")
    }
}
