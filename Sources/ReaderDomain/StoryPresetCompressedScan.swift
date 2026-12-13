import Foundation

/// Read only. Resolve complete literal gzip members one at a time. Never return
/// decompressed bytes or script-supplied identifiers to the UI or a runtime.
public struct StoryPresetCompressedScan: Sendable, Equatable {
    public private(set) var decoded = 0
    public private(set) var unreadable = 0
    public private(set) var hostNames = Set<String>()
    public private(set) var browserNames = Set<String>()
    public private(set) var libraryNames = Set<String>()

    private static let literal = try! NSRegularExpression(pattern: #"(["'\x60])(H4sI[A-Za-z0-9+/]*+={0,2})\1"#)
    private static let host = "getContext getVariables replaceVariables getChatMessages setChatMessages getWorldbook getLorebookEntries getTavernRegexes getRegexedString getPreset getScriptId getCharaFilename registerMacro MacroRegistry registerSlashCommand SlashCommandParser triggerSlash setExtensionPrompt generateRaw getTokenCountAsync getApiUrl doExtrasFetch Mvu"
    private static let browser = "indexedDB localStorage sessionStorage Worker SharedWorker BroadcastChannel WebSocket EventSource XMLHttpRequest fetch clipboard MutationObserver ResizeObserver"
    private static let libraries = (StoryTavernLibrary.suggestions + [
        "YAML", "jsyaml", "diff_match_patch", "toastr", "Cropper"
    ]).joined(separator: " ")

    public static func analyze(_ task: StoryPresetScheduledTask) async throws -> Self {
        try Task.checkCancellation()
        var result = Self()
        guard task.helperScriptJSON != nil, task.commands.contains("DecompressionStream") else { return result }
        let source = task.commands as NSString
        literal.enumerateMatches(in: task.commands, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            autoreleasepool {
                guard let bytes = StoryTavernHelperGzip.inflateLiteral(source.substring(with: match.range(at: 2))),
                      String(data: bytes, encoding: .utf8) != nil else {
                    result.unreadable += 1
                    return
                }
                result.decoded += 1
                result.hostNames.formUnion(names(host, in: bytes))
                result.browserNames.formUnion(names(browser, in: bytes))
                result.libraryNames.formUnion(names(libraries, in: bytes))
            }
        }
        try Task.checkCancellation()
        return result
    }

    /// Byte searches avoid materializing millions of tokens for a bundled helper.
    /// Comments, dead branches and bundled implementations may all contain these names.
    private static func names(_ markers: String, in bytes: Data) -> Set<String> {
        func identifier(_ c: UInt8) -> Bool {
            (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 || c == 36
        }
        var result = Set<String>()
        for name in markers.split(separator: " ") {
            if Task.isCancelled { break }
            let needle = Data(name.utf8)
            var start = bytes.startIndex
            while start < bytes.endIndex, let match = bytes.range(of: needle, in: start..<bytes.endIndex) {
                if (match.lowerBound == bytes.startIndex || !identifier(bytes[match.lowerBound - 1])),
                   (match.upperBound == bytes.endIndex || !identifier(bytes[match.upperBound])) {
                    result.insert(String(name))
                    break
                }
                if Task.isCancelled { break }
                start = match.upperBound
            }
        }
        return result
    }
}
