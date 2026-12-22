import ReaderDomain
import SwiftUI

private actor StoryThoughtPanelRenderer {
    func panels(for source: String, pipeline: StoryRegexPipeline, depth: Int, messageDepth: Int?) -> [String] {
        guard !Task.isCancelled else { return [] }
        return pipeline.thoughtPanels(in: source, depth: depth, visibleMessageDepth: messageDepth)
    }
}

/// Constructed only inside an expanded thinking card. The second disclosure
/// keeps a template's web view unloaded until the user asks to see that panel.
@MainActor
struct StoryPresetThoughtPanel: View {
    let source: String
    let pipeline: StoryRegexPipeline
    let depth: Int
    let messageDepth: Int?
    let sequence: Int
    let style: StoryResolvedStyle
    let interactiveBridgeEnabled: Bool
    let branchVariables: [String: String]
    let onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

    private struct Key: Equatable {
        let source: String
        let rules: String
        let sequence: Int
        let depth: Int
        let messageDepth: Int?
        let interactive: Bool
    }

    @State private var loaded: Key?
    @State private var panels = [String]()
    @State private var expanded = false
    @Environment(\.storyTheaterWillMutateInlineLayout) private var onWillMutateInlineLayout

    init?(source: String, pipeline: StoryRegexPipeline, depth: Int, messageDepth: Int?, sequence: Int,
          latestFloor: Int, floorLimit: Int, style: StoryResolvedStyle, enabled: Bool,
          interactive: Bool, variables: [String: String],
          onBridgeCommand: @escaping @MainActor (StorySTscriptBridgeRequest) async -> String) {
        guard enabled, pipeline.hasDisplayPanelTemplates,
              StoryFrontendBlockParser.shouldRender(floor: sequence, latestFloor: latestFloor, recentFloors: floorLimit)
        else { return nil }
        self.source = source
        self.pipeline = pipeline
        self.depth = depth
        self.messageDepth = messageDepth
        self.sequence = sequence
        self.style = style
        interactiveBridgeEnabled = interactive
        branchVariables = interactive ? variables : [:]
        self.onBridgeCommand = onBridgeCommand
    }

    var body: some View {
        let key = Key(source: source, rules: pipeline.cacheFingerprint, sequence: sequence, depth: depth,
                      messageDepth: messageDepth, interactive: interactiveBridgeEnabled)
        VStack(alignment: .leading, spacing: 0) {
            if loaded == key, !panels.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        onWillMutateInlineLayout()
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(style.accent)
                            Text("预设思考面板")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(style.accent)
                            Spacer(minLength: 4)
                        }
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if expanded {
                        ForEach(panels.indices, id: \.self) { index in
                            StoryHTMLBlockWebView(
                                html: panels[index], style: style,
                                interactiveBridgeEnabled: interactiveBridgeEnabled,
                                branchVariables: interactiveBridgeEnabled ? branchVariables : [:],
                                globalVariables: interactiveBridgeEnabled ? StoryGlobalVariablesStore.load() : [:],
                                latestFloor: interactiveBridgeEnabled ? sequence : 0,
                                badgeTitle: "思考面板", badgeIcon: "rectangle.3.group",
                                accessibilityID: "story.thinking.panel.\(sequence).\(index)",
                                onBridgeCommand: onBridgeCommand)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .task(id: key) {
            expanded = false
            let results = await StoryThoughtPanelRenderer().panels(for: source, pipeline: pipeline,
                                                                   depth: depth, messageDepth: messageDepth)
            guard !Task.isCancelled else { return }
            let filtered = results.filter { !StoryTurnNarrationContentView.isBlankHTMLFragment($0) }
            if !filtered.isEmpty {
                onWillMutateInlineLayout()
            }
            panels = filtered
            loaded = key
        }
    }
}
