import Foundation
import zlib

/// A fallback for an enabled helper's embedded gzip literal, not an archive
/// importer. The caller must also verify the page and the current execution grant.
public enum StoryTavernHelperGzip {
    /// The mounted speaker may be a temporary routing choice, or from a
    /// timeline prefix. The live grant is still the one on that same member.
    public struct CardAccess: Sendable {
        private let sessionID: UUID
        private let member: UUID?
        private let manualSpeaker: UUID?
        private let rewinding: Bool
        private let card: StoryCardFields
        private let scriptID: String

        public init?(session: StorySession, scriptID: String, original: String, rewinding: Bool = false) {
            guard !session.isPlayerImpersonation, !session.isNarratorGeneration,
                  let card = session.speakerCard, session.profile?.cast == nil || session.speakerID != nil,
                  card.enabledHelperScripts.contains(where: {
                      $0.id.utf8.elementsEqual(scriptID.utf8) && $0.helperScriptJSON != nil &&
                      $0.content.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(original.utf8)
                  }) else { return nil }
            sessionID = session.id
            member = session.speakerID
            manualSpeaker = session.routingSourceSpeakerID ?? session.speakerID
            self.rewinding = rewinding
            self.card = card
            self.scriptID = scriptID
        }

        func permits(_ live: StorySession) -> Bool {
            guard live.id == sessionID, !live.isPlayerImpersonation, !live.isNarratorGeneration,
                  rewinding || live.speakerID == manualSpeaker else { return false }
            let current: StoryCardFields?
            if let member {
                current = live.profile?.cast?.members.first { $0.id == member && ($0.isPresent || rewinding) }?.card
            } else {
                guard live.profile?.cast == nil else { return false }
                current = live.profile?.tavernCard
                if card.sourceID == nil, current?.name != card.name { return false }
            }
            guard let current, current.sourceID == card.sourceID,
                  StoryCardFields.sameHelperScripts(card.helperScripts, current.helperScripts) else { return false }
            return current.enabledHelperScripts.contains { $0.id.utf8.elementsEqual(scriptID.utf8) }
        }

        public func permitted(using service: LibraryService) async -> Bool {
            guard !Task.isCancelled, let live = try? await service.store.storyCastSnapshot(sessionID) else { return false }
            return !Task.isCancelled && permits(live)
        }
    }

    /// Called only after the host verified the current document and permission.
    /// Inspect the wrapper actually mounted in that document. A caller cannot
    /// submit an arbitrary compressed file, a prefix, or a dynamically joined string.
    public static func unpackEmbedded(_ base64: String, in source: String) async -> String? {
        guard !Task.isCancelled, base64.hasPrefix("H4sI"), base64.utf8.count < source.utf8.count,
              source.contains("DecompressionStream"), source.contains("gzip"),
              ["'", "\"", "\u{60}"].contains(where: { quote in
                  source.range(of: quote + base64 + quote, options: .literal) != nil
              }), !Task.isCancelled, let bytes = inflateLiteral(base64), !Task.isCancelled else { return nil }
        return bytes.base64EncodedString()
    }

    public static func unpack(_ base64: String, in task: StoryPresetScheduledTask) -> Data? {
        guard !task.disabled, task.usesBrowserHost, task.helperScriptJSON != nil,
              task.commands.contains("DecompressionStream"), base64.hasPrefix("H4sI"),
              task.commands.contains(base64) else { return nil }
        return inflateLiteral(base64)
    }

    /// Shared by the read-only inspector and the runtime after source checks.
    static func inflateLiteral(_ base64: String) -> Data? {
        guard base64.hasPrefix("H4sI"), let data = Data(base64Encoded: base64),
              let length = uInt(exactly: data.count) else { return nil }
        var stream = z_stream()
        // gzip wrapper only. zlib verifies the member trailer and CRC.
        let gzipWindowBits: Int32 = 15 + 16
        guard inflateInit2_(&stream, gzipWindowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }
        return data.withUnsafeBytes { input -> Data? in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = length
            var result = Data()
            var scratch = [UInt8](repeating: 0, count: 32 * 1024)
            while !Task.isCancelled {
                let status = scratch.withUnsafeMutableBytes { output in
                    stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(output.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { return nil }
                let count = scratch.count - Int(stream.avail_out)
                // Match the existing card inflater and plugin memory budget.
                guard count <= StoryBuffer.maxBytes - result.count else { return nil }
                result.append(contentsOf: scratch.prefix(count))
                if status == Z_STREAM_END { return stream.avail_in == 0 ? result : nil }
            }
            return nil
        }
    }
}
