import Foundation
import ReaderDomain
import SwiftUI

struct StoryTavernPackageFile: Identifiable {
    struct Target: Equatable {
        let name: String
        let enabled: Bool
        let revision: UUID?
    }
    let id = UUID()
    let url: URL
    let installed: [String: Target]

    @MainActor
    init(url: URL) {
        self.url = url
        installed = Self.targets()
    }

    @MainActor
    private static func targets() -> [String: Target] {
        let ids = StoryDeclarativePluginSettings.installationIDs
        return Dictionary(StoryDeclarativePluginSettings.loadLight().map {
            ($0.id, Target(name: $0.name, enabled: $0.enabled, revision: ids[$0.id]))
        }, uniquingKeysWith: { current, _ in current })
    }

    @MainActor
    func checkTarget(_ id: String) throws {
        guard installed[id] == Self.targets()[id] else { throw StoryPackageChanged.changed }
    }

    private enum StoryPackageChanged: LocalizedError {
        case changed
        var errorDescription: String? { "已安装的版本或启用状态有变化，请关闭预览后重新选择扩展包。" }
    }
}

@MainActor
struct StoryTavernPackageReview: View {
    let file: StoryTavernPackageFile
    @Binding var enableNew: Bool
    let onInstall: (StoryRemotePluginInstallResult) throws -> Void
    @Environment(\.dismiss) private var dismiss

    private struct Request: Hashable {
        let path: String
        let assets: Set<String>
        let id = UUID()
    }

    @State private var package: StoryTavernLocalPackage?
    @State private var request: Request?
    @State private var preview: StoryTavernLocalPackage.Preview?
    @State private var selected = Set<String>()
    @State private var loading = true
    @State private var problem: String?
    @State private var confirmReplacement = false

    var body: some View {
        NavigationStack {
            StoryWorkshopReviewList { appearance in
                Section {
                    HStack(spacing: 12) {
                        YueSeal(systemImage: "doc.zipper", appearance: appearance, selected: preview != nil)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: file.url.lastPathComponent).font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("本地扩展包 · ZIP").font(.caption).foregroundStyle(appearance.secondary)
                        }
                    }
                    Text("只在本机解析清单和依赖。安装前请核对来源和脚本内容。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let package, package.manifests.count > 1 {
                        Picker("选择扩展", selection: Binding(get: { request?.path ?? "" }, set: { path in choose(path) })) {
                            Text("请选择").tag("")
                            ForEach(package.manifests, id: \.self) { path in Text(path).tag(path) }
                        }
                    } else if let request {
                        Text(request.path).font(.caption).textSelection(.enabled)
                    }
                }
                if loading { ProgressView(package == nil ? "正在读取目录…" : "正在核对入口与资源…") }
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(appearance.sealAccent)
                        if let request { Button("重新检查") { check(request.path) } }
                    }
                }
                if let preview, preview.manifestPath == request?.path {
                    summary(preview, appearance: appearance)
                    assets(preview)
                    Section {
                        if selected != preview.selected || selected != request?.assets {
                            Button { check(preview.manifestPath) } label: {
                                Label("更新预览", systemImage: "arrow.clockwise")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                                .buttonStyle(.bordered)
                                .disabled(loading)
                            Text("资源选择已改变，核对新预览后再安装。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if let name = file.installed[preview.result.spec.id]?.name {
                            Button { confirmReplacement = true } label: {
                                Label("替换已安装的「\(name)」", systemImage: "arrow.triangle.2.circlepath")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                                .buttonStyle(.bordered)
                                .tint(appearance.sealAccent)
                                .disabled(loading || problem != nil)
                        } else {
                            StoryNewPluginChoice(enableNew: $enableNew)
                            Button { install(preview) } label: {
                                Label((enableNew ? "安装并启用" : "安装") + "「\(preview.result.spec.name)」",
                                      systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                                .buttonStyle(.borderedProminent)
                                .disabled(loading || problem != nil)
                        }
                    } footer: {
                        Text("有变动的脚本和资源包会先停用，回到扩展列表后可手动开启。")
                    }
                }
            }
            .navigationTitle("检查本地扩展包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .confirmationDialog("以预览的插件和资源替换当前版本？", isPresented: $confirmReplacement, titleVisibility: .visible) {
                Button("替换", role: .destructive) { if let preview { install(preview) } }
                Button("取消", role: .cancel) {}
            }
            .task { await inspect() }
            .task(id: request) { await prepare(request) }
        }
    }

    @ViewBuilder
    private func summary(_ item: StoryTavernLocalPackage.Preview, appearance: LibraryAppearance) -> some View {
        let plugin = item.result
        Section("扩展信息") {
            Text(plugin.spec.name).font(.headline)
            StoryWorkshopMetrics(appearance: appearance, items: [
                .init("纳入文件", "\(item.included.count)"),
                .init("预览大小", formatted(UInt64(item.bytes))),
                .init("待核对接口", "\(plugin.unmappedFeatures.count)", attention: !plugin.unmappedFeatures.isEmpty)
            ])
            if let version = plugin.version { LabeledContent("版本", value: version) }
            if let bundle = plugin.bundle {
                LabeledContent("入口", value: bundle.entryPath)
                if let info = bundle.manifest {
                    list("依赖扩展", info.dependencies)
                    list("所需 Extras 模块", info.requires)
                    list("可选 Extras 模块", info.optional)
                    if let name = info.interceptor { LabeledContent("请求拦截器", value: name) }
                }
                if let data = bundle.files[bundle.entryPath] {
                    NavigationLink("核对入口脚本") {
                        StoryWorkshopSourceText(title: "宿主入口脚本", source: .bytes(data))
                    }
                }
                if let missing = bundle.missingAssetCount, missing > 0 {
                    Text("有 \(missing) 处静态资源引用未解析，界面可能不完整。")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if let note = item.serverDependencyNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("story.tavern.package.serverDependencyNote")
            }
            list("仍需核对的接口", plugin.unmappedFeatures)
        }
    }

    @ViewBuilder
    private func list(_ label: String, _ values: [String]) -> some View {
        if !values.isEmpty { LabeledContent(label, value: values.joined(separator: "、")) }
    }

    @ViewBuilder
    private func assets(_ item: StoryTavernLocalPackage.Preview) -> some View {
        Section("安装内容") {
            LabeledContent("资源总量", value: formatted(UInt64(item.bytes)))
            DisclosureGroup("已纳入 \(item.included.count) 个文件") {
                ForEach(item.included, id: \.self) { path in
                    Text(path).font(.caption).textSelection(.enabled)
                }
            }
        }
        if !item.additional.isEmpty {
            Section {
                DisclosureGroup("手选动态资源 · 已选 \(selected.count)") {
                    ForEach(item.additional) { file in
                        Toggle(isOn: Binding(
                            get: { selected.contains(file.path) },
                            set: { value in
                                if value { selected.insert(file.path) }
                                else { selected.remove(file.path) }
                            }
                        )) {
                            VStack(alignment: .leading) {
                                Text(file.path).font(.callout)
                                Text(formatted(file.size)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(loading)
                    }
                }
            } footer: {
                Text("运行时才拼出的模块、模板或图片路径可能无法自动发现。只勾选插件需要的文件，脚本可读取这些内容。")
            }
        }
    }

    private func formatted(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    private func inspect() async {
        guard package == nil else { return }
        loading = true
        do {
            let opened = try await StoryTavernLocalPackage.inspect(file.url)
            try Task.checkCancellation()
            package = opened
            if opened.manifests.count == 1, let path = opened.manifests.first { choose(path) }
            else { loading = false }
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
            loading = false
        }
    }

    private func choose(_ path: String) {
        selected = []
        preview = nil
        check(path)
    }

    private func check(_ path: String) {
        problem = nil
        loading = !path.isEmpty
        request = path.isEmpty ? nil : Request(path: path, assets: selected)
    }

    private func prepare(_ selection: Request?) async {
        guard let selection, let package else { return }
        guard preview?.manifestPath != selection.path || preview?.selected != selection.assets || loading else { return }
        defer { if request == selection, !Task.isCancelled { loading = false } }
        do {
            let result = try await package.prepare(manifest: selection.path, adding: selection.assets)
            guard !Task.isCancelled, request == selection else { return }
            preview = result
            problem = nil
        } catch {
            guard !Task.isCancelled, request == selection else { return }
            problem = error.localizedDescription
        }
    }

    private func install(_ item: StoryTavernLocalPackage.Preview) {
        guard !loading, problem == nil, selected == item.selected, request?.assets == selected,
              request?.path == item.manifestPath else { return }
        do {
            try file.checkTarget(item.result.spec.id)
            try onInstall(item.result)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
