import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// Button labels are neither stable identifiers nor an instruction to execute.
/// Scripts without an installed settings page share the live host's button bar.
struct StoryTheaterPluginShortcut: Identifiable, Equatable, Sendable {
    enum ID: Hashable, Sendable {
        case plugin(String), tools, buttons
    }

    let id: ID
    let sessionID: UUID
    let title: String
    let installation: UUID?

    var accessibilityID: String {
        switch id {
        case .plugin(let key): "story.floatingOrb.plugin." + key
        case .tools: "story.floatingOrb.tools"
        case .buttons: "story.floatingOrb.buttons"
        }
    }

    static func tools(in sessionID: UUID) -> Self {
        Self(id: .tools, sessionID: sessionID, title: "原版工具", installation: nil)
    }

    static func buttons(in sessionID: UUID) -> Self {
        Self(id: .buttons, sessionID: sessionID, title: "脚本按钮", installation: nil)
    }

    @MainActor
    static func installed(in sessionID: UUID) async -> [Self] {
        let versions = StoryDeclarativePluginSettings.installationIDs
        let entries = await Task.detached(priority: .userInitiated) {
            StoryDeclarativePluginStorage.panelEntries()
        }.value
        guard !Task.isCancelled, versions == StoryDeclarativePluginSettings.installationIDs else { return [] }
        return shortcuts(for: entries, in: sessionID, versions: versions)
    }

    static func shortcuts(for entries: [StoryDeclarativePluginStorage.PanelEntry], in sessionID: UUID,
                          versions: [String: UUID]) -> [Self] {
        let counts = Dictionary(grouping: entries, by: \.title).mapValues(\.count)
        var index = [String: Int]()
        return entries.map { entry in
            index[entry.title, default: 0] += 1
            let suffix = counts[entry.title] == 1 ? "" : " · \(index[entry.title, default: 0])"
            return Self(id: .plugin(entry.id), sessionID: sessionID, title: entry.title + suffix,
                        installation: versions[entry.id])
        }
    }

    @MainActor
    var isCurrent: Bool {
        guard case .plugin(let key) = id else { return true }
        return installation == StoryDeclarativePluginSettings.installationIDs[key]
    }

    @MainActor
    func resolve() async -> StoryPluginSettingsTarget? {
        guard case .plugin(let id) = id, isCurrent else { return nil }
        let plugin = await Task.detached(priority: .userInitiated) {
            StoryDeclarativePluginStorage.loadEnabled(matching: id).first
        }.value
        guard !Task.isCancelled, isCurrent, let plugin, plugin.id == id else { return nil }
        return StoryPluginSettingsTarget(plugin, reviewed: installation)
    }
}

@MainActor
struct StoryTheaterPluginMenu: View {
    let shortcut: StoryTheaterPluginShortcut
    let sessionID: UUID
    let service: LibraryService?
    let appearance: LibraryAppearance
    @Environment(\.dismiss) private var dismiss
    @State private var target: StoryPluginSettingsTarget?
    @State private var unavailable = false

    var body: some View {
        Group {
            if unavailable || sessionID != shortcut.sessionID || !shortcut.isCurrent {
                VStack(spacing: 16) {
                    Text("本局或插件已变更，请重新打开快捷菜单。")
                    Button("关闭") { dismiss() }.frame(minHeight: 44)
                }
                .padding()
            } else if shortcut.id == .buttons || shortcut.id == .tools {
                StoryPersistentWebHostInteractiveSheet(sessionID: sessionID, service: service, appearance: appearance,
                    initialSection: shortcut.id == .buttons ? .buttons : .tools)
            } else if let target {
                StoryPluginSettingsSheet(target: target, sessionID: sessionID, service: service,
                                         appearance: appearance, startInOriginal: true, initialSection: .author)
            } else {
                ProgressView("正在打开插件面板…")
                    .task(id: shortcut) {
                        let resolved = await shortcut.resolve()
                        guard !Task.isCancelled else { return }
                        target = resolved
                        unavailable = resolved == nil
                    }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in
            if !shortcut.isCurrent { unavailable = true }
        }
    }
}
