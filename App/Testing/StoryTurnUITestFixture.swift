#if DEBUG && targetEnvironment(simulator)
import Foundation
import ReaderDomain
import SwiftUI

/// Only the UI test's temporary library can select this transport. Drive the
/// real preparation, pending row, cancellation, archive and commit from the UI.
/// The synthetic executor always completes locally or throws, never declines.
@MainActor
final class StoryTurnUITestFixture: ObservableObject {
    nonisolated static let requested = StoryOfflineTurnFixture.requested

    static let shared = StoryTurnUITestFixture()
    static let configuration = StoryModelConfiguration(
        endpoint: URL(string: "https://story-fixture.invalid/v1/chat/completions")!,
        model: "synthetic-turn", directStorySend: true
    )

    nonisolated static func seed(in service: LibraryService, book: LibraryBook) async throws {
        let room = try await service.startStory(book: book, roleKind: .original, roleName: "合成归舟人", premise: "")
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_TURN_PAIR"] == "1" {
            try await seedReadingPair(in: service, room: room)
            return
        }
        for index in 1...7 {
            let turn = try await service.store.playStoryTurn(sessionID: room.id, expectedCount: index - 1,
                                                             action: "我拾起第\(index)盏灯。")
            let text = index == 6 || index == 7
                ? paragraphs("旧幕\(index)") + "\n\n旧幕\(index)的灯仍然亮着。"
                : "小舟驶过第\(index)座桥。"
            _ = try await service.editStoryTurn(sessionID: room.id, turnID: turn.id, action: nil, narration: text, expected: turn)
        }
    }

    private nonisolated static func seedReadingPair(in service: LibraryService, room: StorySession) async throws {
        let panel = """
        <!doctype html><html><body><div id="stamp">潮汐记录</div>
        <script>setTimeout(()=>document.getElementById('stamp').style.height='165px', 250)</script>
        </body></html>
        """
        for n in 1...2 {
            let entry = try await service.store.playStoryTurn(sessionID: room.id, expectedCount: n - 1,
                action: n == 1 ? "我绕过芦丛。" : "我扶稳船舷。")
            let thought = String(repeating: "水面微光，岸边芦苇随风摇曳。", count: n == 1 ? 91 : 55)
            let story = "<thinking>" + thought + "</thinking>\n" + paragraphs("潮声\(n)")
                + (n == 1 ? "\n\n[img: a silver creek]\n\n" + panel + "\n\n前一幕的余响。" : "\n\n第二幕的远帆。")
            _ = try await service.editStoryTurn(sessionID: room.id, turnID: entry.id, action: nil,
                                                 narration: story, expected: entry)
        }
    }

    private nonisolated static func paragraphs(_ prefix: String) -> String {
        (1...16).map { "\(prefix)·\($0)　河面映着远山的轮廓，船桨划过，一圈一圈波纹向两岸散去。" }
            .joined(separator: "\n\n")
    }

    enum Step: Sendable { case more, finish, fail }
    @Published private(set) var ready = false
    private var steps: AsyncStream<Step>.Continuation?

    func send(_ step: Step) { steps?.yield(step) }

    static let executor: StoryVirtualGenerationBridge.Executor = { _, config, _, _, _, partial in
        try await shared.respond(configuration: config, partial: partial)
    }

    private func respond(configuration: StoryModelConfiguration, partial: @escaping @Sendable (String) async -> Void)
        async throws -> StoryVirtualGenerationResult {
        guard Self.requested, configuration == Self.configuration, steps == nil else { throw URLError(.badServerResponse) }
        let (stream, continuation) = AsyncStream<Step>.makeStream()
        steps = continuation
        ready = true
        defer {
            continuation.finish()
            steps = nil
            ready = false
        }
        var parts = [String]()
        for await step in stream {
            try Task.checkCancellation()
            switch step {
            case .more:
                let n = parts.count + 1
                parts.append(Self.paragraphs("新段\(n)") + "\n\n新段\(n)已抵达。")
                await partial(parts.joined(separator: "\n\n"))
            case .finish:
                if parts.isEmpty { parts.append(Self.paragraphs("整幕")) }
                parts.append("归舟抵岸，灯火落定。")
                return StoryVirtualGenerationResult(text: parts.joined(separator: "\n\n"))
            case .fail:
                throw URLError(.networkConnectionLost)
            }
        }
        throw CancellationError()
    }
}

@MainActor
struct StoryTurnUITestControls: View {
    @ObservedObject private var fixture = StoryTurnUITestFixture.shared

    var body: some View {
        if fixture.ready {
            HStack {
                Button("一段") { fixture.send(.more) }.accessibilityIdentifier("ui.turn.more")
                Button("完成") { fixture.send(.finish) }.accessibilityIdentifier("ui.turn.finish")
                Button("中断") { fixture.send(.fail) }.accessibilityIdentifier("ui.turn.fail")
            }
            .buttonStyle(.bordered)
        }
    }
}
#endif
