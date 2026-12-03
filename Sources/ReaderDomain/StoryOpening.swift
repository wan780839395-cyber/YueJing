import CryptoKit
import Foundation
import TXTCore

extension LibraryService {
    /// No reading lease or progress writes. Read from the managed catalog, not the Files URL.
    public func storyOpening(for requested: LibraryBook) async throws -> String {
        try Task.checkCancellation()
        guard let book = try await store.book(id: requested.id), book.versionID == requested.versionID,
              book.format == requested.format, book.addedAt == requested.addedAt else { throw LibraryError.missingBook }
        switch book.format {
        case .epub:
            let url = try await store.epubFileURL(bookID: book.id)
            guard try EPUBResourceStore.sourceDigest(url) == book.id else { throw LibraryError.changedFile }
            let snapshot = try await store.storedEPUBSnapshot(bookID: book.id)
            guard snapshot.package.versionID == book.versionID else { throw LibraryError.changedFile }
            return try StoryOpeningText.from(package: snapshot.package)
        case .txt:
            guard let encoding = book.encoding else { throw LibraryError.invalidEncoding }
            let url = try await store.fileURL(bookID: book.id)
            let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == book.byteCount else {
                throw LibraryError.changedFile
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var digest = SHA256(), prefix = Data(), count = 0
            let limit = 64 * 1024
            while let chunk = try file.read(upToCount: limit), !chunk.isEmpty {
                try Task.checkCancellation()
                guard chunk.count <= book.byteCount - count else { throw LibraryError.changedFile }
                count += chunk.count
                digest.update(data: chunk)
                prefix.append(contentsOf: chunk.prefix(limit - prefix.count))
            }
            guard count == book.byteCount, digest.finalize().map({ String(format: "%02x", $0) }).joined() == book.id else {
                throw LibraryError.changedFile
            }
            let decoder = TXTProcessor()
            // A verified file may be cut inside a 2–4 byte scalar. Only trim an artificial trailing boundary.
            let trimLimit = count > prefix.count ? 3 : 0
            for trim in 0...trimLimit {
                try Task.checkCancellation()
                do {
                    let document = try await decoder.decode(Data(prefix.dropLast(trim)), using: encoding)
                    let text = document.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { return StoryOpeningText.from(text: text) }
                    break
                } catch TXTError.malformedInput(_, let offset) where trim < trimLimit && offset.value >= prefix.count - trim - 4 {
                    continue
                }
            }
        }
        throw StoryLaunchError.missingOpening
    }
}

/// Preview first. Generating a prologue never appends a turn or changes the frozen book excerpt.
public enum StoryImmersiveOpeningGenerator {
    public struct Draft: Sendable {
        public let messages: [StoryModelMessage]
        public let configuration: StoryModelConfiguration
        let body: Data
    }

    /// Prepare a preview in the launch wizard, before creating a durable session.
    public static func prepareOpeningDraft(book: LibraryBook, excerpt: String, roleKind: StoryRoleKind, roleName: String,
                                           premise: String, profile: StoryCharacterProfile?, configuration: StoryModelConfiguration,
                                           preset: StoryPresetVersion? = nil) throws -> Draft {
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryLaunchError.missingOpening }
        let seed = StorySession(id: UUID(), bookID: book.id, versionID: book.versionID, bookTitle: book.title, roleKind: roleKind,
                                roleName: roleName, premise: premise, opening: excerpt, presetID: preset?.summary.id,
                                createdAt: Date(), profile: profile)
        return try prepareOpeningDraft(session: seed, configuration: configuration, preset: preset)
    }

    public static func prepareOpeningDraft(session: StorySession, configuration: StoryModelConfiguration,
                                           preset: StoryPresetVersion? = nil) throws -> Draft {
        let prompt = "根据原著开篇与角色档案写本分支序幕，以可立即回应的入场钩子收尾。不替玩家决定行动。\n"
            + (session.profile?.promptText ?? session.premise)
        var seed = session
        seed.customOpening = nil
        let draft = try StoryGenerationBuilder.prepare(session: seed, turns: [], preset: preset, action: prompt,
                                                       configuration: configuration, includeTurnSidecars: false)
        return Draft(messages: draft.messages, configuration: configuration, body: draft.body)
    }

    public static func generateOpening(_ draft: Draft, onPartial: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> String {
        try await generateOpening(draft) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body, onPartial: onPartial)
        }
    }

    static func generateOpening(_ draft: Draft, completion: StoryCompletion) async throws -> String {
        let raw = try await completion(draft.configuration, draft.body)
        try Task.checkCancellation()
        let text = StoryMemoryProtocol.sections(raw).narration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoryGenerationError.incomplete }
        return text
    }

    public static func composeOfflineOpening(session: StorySession) -> String {
        composeOfflineOpening(excerpt: session.opening, roleName: session.roleName, premise: session.premise, profile: session.profile)
    }

    public static func composeOfflineOpening(excerpt: String, roleName: String, premise: String, profile: StoryCharacterProfile?) -> String {
        let lines = ["书页翻开：\n「\(excerpt)」", "此刻走进故事的是\(roleName)。",
                     profile?.identity ?? premise, profile?.background ?? "", profile?.personality ?? "", profile?.entryHook ?? ""]
        return lines.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n\n故事停在了你的第一步。你准备如何入场？"
    }
}
