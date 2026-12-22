import Combine
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Shared iOS 16.6 document picker bridge for AI Story imports (presets, WorldBook,
/// Quick Replies, declarative plugin rules, and static JS plugin mapping).
///
/// Always browses `[.item]` with `asCopy: true` so iCloud Drive and third-party file
/// providers that advertise `.json` / `.js` as generic `public.item` / `public.data`
/// remain selectable. Extension validation happens strictly after a local copy URL
/// is delivered, and results are handed off only after sheet dismissal settles.
@MainActor
struct StoryDocumentFilePicker: UIViewControllerRepresentable {
    enum Kind: String, Equatable, Hashable, Sendable {
        case presetJSON
        case worldBookJSON
        case characterCard
        case chatJSONL
        case quickRepliesJSON
        case pluginRuleJSON
        case pluginPackage
        case pluginScript
    }

    struct Attempt: Identifiable, Equatable, Sendable {
        let id: UUID
        let kind: Kind
        let allowedExtensions: Set<String>

        init(id: UUID = UUID(), kind: Kind, allowedExtensions: Set<String>) {
            self.id = id
            self.kind = kind
            self.allowedExtensions = Set(allowedExtensions.map { $0.lowercased() })
        }
    }

    enum Outcome: Equatable, Sendable {
        case selected(URL)
        case unsupported
        case unavailable
        case cancelled
    }

    static let browsingTypes: [UTType] = [.item]

    let attempt: Attempt
    private let ownedCoordinator: Coordinator?
    private let complete: (@MainActor (Outcome) -> Void)?

    init(attempt: Attempt, coordinator: Coordinator) {
        self.attempt = attempt
        self.ownedCoordinator = coordinator
        self.complete = nil
    }

    init(attempt: Attempt, complete: @escaping @MainActor (Outcome) -> Void) {
        self.attempt = attempt
        self.ownedCoordinator = nil
        self.complete = complete
    }

    static func selection(_ urls: [URL], allowedExtensions: Set<String>) -> Outcome {
        guard urls.count == 1, let url = urls.first, url.isFileURL else {
            return .unavailable
        }
        let ext = url.pathExtension.lowercased()
        let normalizedAllowed = Set(allowedExtensions.map { $0.lowercased() })
        guard !ext.isEmpty, normalizedAllowed.contains(ext) else {
            return .unsupported
        }
        return .selected(url)
    }

    /// Reads bytes from either an `asCopy: true` local inbox copy (where
    /// `startAccessingSecurityScopedResource()` returns `false`) or a security-scoped URL.
    static func readData(from url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try Data(contentsOf: url)
    }

    func makeCoordinator() -> Coordinator {
        if let ownedCoordinator {
            return ownedCoordinator
        }
        let callback = complete
        return Coordinator(attempt: attempt) { _, outcome in
            callback?(outcome)
        }
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.browsingTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let attempt: Attempt
        private var completion: (@MainActor (Attempt, Outcome) -> Void)?

        init(attempt: Attempt, completion: @escaping @MainActor (Attempt, Outcome) -> Void) {
            self.attempt = attempt
            self.completion = completion
            super.init()
        }

        private func finish(_ outcome: Outcome) {
            guard let callback = completion else { return }
            completion = nil
            callback(attempt, outcome)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(StoryDocumentFilePicker.selection(urls, allowedExtensions: attempt.allowedExtensions))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(.cancelled)
        }
    }
}

/// Retains the active `StoryDocumentFilePicker.Coordinator` across sheet dismissal and
/// delivers each attempt's outcome exactly once after the sheet has dismissed, regardless
/// of whether UIKit fires the delegate callback before or after SwiftUI's `onDismiss`.
@MainActor
final class StoryDocumentPickerHandoff: ObservableObject {
    @Published var pickerAttempt: StoryDocumentFilePicker.Attempt?

    private var activeAttempt: StoryDocumentFilePicker.Attempt?
    private var retainedCoordinator: StoryDocumentFilePicker.Coordinator?
    private var pendingOutcome: StoryDocumentFilePicker.Outcome?
    private var dismissedAttemptID: UUID?
    private var deliveredAttemptID: UUID?
    private var deliveryHandler: (@MainActor (StoryDocumentFilePicker.Attempt, StoryDocumentFilePicker.Outcome) -> Void)?

    var isPresenting: Bool {
        pickerAttempt != nil
    }

    func present(
        kind: StoryDocumentFilePicker.Kind,
        allowedExtensions: Set<String>,
        deliver: @escaping @MainActor (StoryDocumentFilePicker.Attempt, StoryDocumentFilePicker.Outcome) -> Void
    ) {
        guard pickerAttempt == nil else { return }
        let attempt = StoryDocumentFilePicker.Attempt(kind: kind, allowedExtensions: allowedExtensions)
        activeAttempt = attempt
        pendingOutcome = nil
        dismissedAttemptID = nil
        deliveredAttemptID = nil
        deliveryHandler = deliver
        retainedCoordinator = StoryDocumentFilePicker.Coordinator(attempt: attempt) { [weak self] finishedAttempt, outcome in
            self?.receive(outcome, for: finishedAttempt)
        }
        pickerAttempt = attempt
    }

    func coordinator(for attempt: StoryDocumentFilePicker.Attempt) -> StoryDocumentFilePicker.Coordinator {
        if let retainedCoordinator, retainedCoordinator.attempt.id == attempt.id {
            return retainedCoordinator
        }
        return StoryDocumentFilePicker.Coordinator(attempt: attempt) { [weak self] finishedAttempt, outcome in
            self?.receive(outcome, for: finishedAttempt)
        }
    }

    func handleSheetDismissed() {
        guard let attempt = activeAttempt, deliveredAttemptID != attempt.id else { return }
        dismissedAttemptID = attempt.id
        if let outcome = pendingOutcome {
            deliverNow(attempt: attempt, outcome: outcome)
        }
    }

    func reset() {
        pickerAttempt = nil
        activeAttempt = nil
        retainedCoordinator = nil
        pendingOutcome = nil
        dismissedAttemptID = nil
        deliveredAttemptID = nil
        deliveryHandler = nil
    }

    private func receive(_ outcome: StoryDocumentFilePicker.Outcome, for attempt: StoryDocumentFilePicker.Attempt) {
        guard activeAttempt?.id == attempt.id, deliveredAttemptID != attempt.id else { return }
        pendingOutcome = outcome
        if pickerAttempt?.id == attempt.id {
            pickerAttempt = nil
        }
        if dismissedAttemptID == attempt.id {
            deliverNow(attempt: attempt, outcome: outcome)
        }
    }

    private func deliverNow(attempt: StoryDocumentFilePicker.Attempt, outcome: StoryDocumentFilePicker.Outcome) {
        deliveredAttemptID = attempt.id
        let handler = deliveryHandler
        activeAttempt = nil
        retainedCoordinator = nil
        pendingOutcome = nil
        dismissedAttemptID = nil
        deliveryHandler = nil
        handler?(attempt, outcome)
    }
}
