import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct StoryCharacterCardPackView: View {
    private typealias Pack = StoryCharacterCardPack
    let card: StoryCharacterCardArchive.Summary
    @Environment(\.dismiss) private var dismiss
    @StateObject private var handoff = StoryDocumentPickerHandoff()
    @State private var pack: Pack?
    @State private var selection = Pack.Selection()
    @State private var reviewed = false
    @State private var built: Pack.Output?
    @State private var saved = false
    @State private var work: Task<Void, Never>?
    @State private var notice: String?
    @State private var document: StoryCardExport?
    @State private var exporting = false

    var body: some View {
        NavigationStack {
            StoryCastForm { appearance in
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        YueSeal(systemImage: built == nil ? "doc.on.doc" : "checkmark",
                                appearance: appearance, selected: pack != nil)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: card.name)
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(pack == nil ? "选择配套文件，另存新版" : built == nil ? "选择附入内容，核对冲突" : "新版已核对，原卡保持不变")
                                .font(.footnote).foregroundStyle(appearance.secondary)
                        }
                    }
                    Button { choose() } label: {
                        Label(pack == nil ? "选择构建器 HTML" : "重新选择构建器", systemImage: "doc.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("story.card.pack.select")
                } footer: {
                    Text("只读取文件内明确标出的脚本和文字规范。不会打开网页或执行构建器。动态替换、样式配置、额外正则与世界书联动均跳过，效果可能与原构建器不同。")
                }
                if let pack {
                    Section("原卡") { counts(pack.counts, appearance: appearance) }
                    ForEach(pack.scripts) { script in scriptSection(script) }
                    if let prose = pack.prose { proseSection(pack, text: prose) }
                    reviewSection(pack)
                    if let built, reviewed { resultSection(built, appearance: appearance) }
                }
                if work != nil { ProgressView("正在核对本机文件…") }
                if let notice { Text(notice).font(.footnote) }
            }
            .disabled(work != nil || handoff.isPresenting)
            .navigationTitle("静态附入美化包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onChange(of: selection) { _ in
                reviewed = false
                clearBuild()
            }
            .onChange(of: reviewed) { _ in clearBuild() }
        }
        .sheet(item: $handoff.pickerAttempt, onDismiss: { handoff.handleSheetDismissed() }) { attempt in
            StoryDocumentFilePicker(attempt: attempt, coordinator: handoff.coordinator(for: attempt))
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: selection.includePNG ? .png : .json,
                      defaultFilename: selection.includePNG ? "character-card-new.png" : "character-card-new.json") { result in
            document = nil
            switch result {
            case .success: notice = "已导出新版。卡库原件保持不变。"
            case .failure: notice = "未导出文件。"
            }
        }
        .onDisappear { work?.cancel(); handoff.reset() }
    }

    private func counts(_ value: Pack.Counts, appearance: LibraryAppearance) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("备用开场", value: "\(value.alternates) 条")
            StoryWorkshopMetrics(appearance: appearance, items: [
                .init("脚本", "\(value.activeScripts)/\(value.scripts)"),
                .init("世界书", "\(value.activeEntries)/\(value.entries)"),
                .init("正则", "\(value.activeRegexes)/\(value.regexes)")
            ])
            Text("斜线前为文件内已启用的数量，后为识别总数。脚本仍需单独授权。")
                .font(.caption).foregroundStyle(appearance.secondary)
        }
        .font(.subheadline.monospacedDigit())
    }

    private func scriptSection(_ script: Pack.Script) -> some View {
        let action = selection.scripts[script.id] ?? .skip
        return Section {
            Text(verbatim: script.name).font(.headline)
            Text("正文 \(script.content.utf8.count) 字节 · 包内\(script.enabled ? "启用" : "停用")")
                .font(.footnote).foregroundStyle(.secondary)
            if !script.conflicts.isEmpty {
                Label("存在相同标识或同名项。请核对原卡序号，替换时只更新正文，保留原有标识、名称、开关、按钮和数据。",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if script.hasReservedID {
                Text("原卡目录或空条目已占用该脚本的标识，不能附加为新脚本。")
                    .font(.footnote).foregroundStyle(.orange)
            }
            Picker("处理方式", selection: Binding(
                get: { selection.scripts[script.id] ?? Pack.Action.skip },
                set: { selection.scripts[script.id] = $0 }
            )) {
                Text("跳过").tag(Pack.Action.skip)
                if script.conflicts.isEmpty && !script.hasReservedID {
                    Text("附加完整脚本").tag(Pack.Action.append)
                }
                ForEach(script.conflicts) { conflict in
                    let match = conflict.matchesID ? (conflict.matchesName ? "同标识和名称" : "同标识") : "同名"
                    let state = conflict.enabled ? "启用" : "停用"
                    Text("替换原卡第 \(conflict.id + 1) 项正文 · \(conflict.name) · \(match) · \(state)")
                        .tag(Pack.Action.replaceContent(conflict.id))
                }
            }
            .accessibilityIdentifier("story.card.pack.action.\(script.id)")
            if case let .replaceContent(index) = action {
                Text("将替换原卡第 \(index + 1) 个脚本的正文。").font(.footnote)
                    .yueRevealTransition()
            }
            StoryCardPackText(title: "核对脚本原文", text: script.content)
        } header: { Text(verbatim: script.id).textCase(nil) }
    }

    private func proseSection(_ pack: Pack, text: String) -> some View {
        Section {
            StoryCardPackText(title: "查看文字规范", text: text)
            if pack.targets.isEmpty {
                Text("原卡没有可选择的数组型世界书条目，可以复制文字自行处理。").font(.footnote)
            } else {
                Picker("附加位置", selection: $selection.proseTarget) {
                    Text("不附入").tag(Int?.none)
                    ForEach(pack.targets) { target in
                        Text("第 \(target.id + 1) 条 · \(target.label) · \(target.enabled ? "启用" : "停用")")
                            .tag(Optional(target.id))
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("story.card.pack.bookTarget")
                if let index = selection.proseTarget, let target = pack.targets.first(where: { $0.id == index }) {
                    Text("目标为第 \(index + 1) 条 · \(target.label)")
                    StoryCardPackText(title: "核对条目原文", text: target.content)
                }
            }
        } header: {
            Text("文字规范")
        } footer: {
            Text("仅在手动选择条目后附加到该条末尾，沿用原开关、触发条件和注入位置。此条命中时，文字可能发送给模型。")
        }
    }

    private func reviewSection(_ pack: Pack) -> some View {
        Section {
            let chosen = selection.scripts.values.filter { $0 != .skip }.count
            LabeledContent("本次选配", value: "\(chosen) 个脚本 · \(selection.proseTarget == nil ? "不附文字" : "附加文字")")
                .font(.subheadline.monospacedDigit())
            if pack.supportsPNG { Toggle("保留原图，生成新版 PNG", isOn: $selection.includePNG) }
            Toggle("确认携带卡内脚本和插件数据", isOn: $reviewed)
                .disabled(!selection.hasChanges)
            Button { build(pack) } label: {
                Label("核对新版内容", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
                .buttonStyle(.borderedProminent)
                .disabled(!reviewed || !selection.hasChanges)
                .yueMotion(value: reviewed)
                .accessibilityIdentifier("story.card.pack.prepare")
        } header: {
            Text("独立新卡")
        } footer: {
            Text("保留原卡内置世界书、正则和脚本。过滤可识别的凭据字段，正文、链接、代码和未知扩展仍可能包含私密信息。不会复制阅境脚本授权。导入其他软件后可能运行代码。"
                 + (selection.includePNG ? "保留图像与动画，移除旧文本块和 EXIF。" : "JSON 不携带图片与 CHARX 附件。"))
        }
    }

    private func resultSection(_ output: Pack.Output, appearance: LibraryAppearance) -> some View {
        Section {
            Label("新增脚本 \(output.added) 个 · 替换正文 \(output.replaced) 处 · \(output.appendedProse ? "已附加文字" : "未附加文字")",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(appearance.accent)
            counts(output.counts, appearance: appearance)
            Text("已重新读取新版并核对结构，尚未运行脚本。").font(.footnote).foregroundStyle(.secondary)
            Button { save(output) } label: {
                Label(saved ? "新版已存入卡库" : "另存到卡库", systemImage: saved ? "checkmark" : "square.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
                .buttonStyle(.borderedProminent)
                .disabled(saved)
                .yueMotion(value: saved)
                .accessibilityIdentifier("story.card.pack.save")
            Button {
                document = StoryCardExport(output.file.fileData)
                exporting = true
            } label: {
                Label(selection.includePNG ? "导出新版 PNG" : "导出新版 JSON", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("story.card.pack.export")
        } header: { Text("新版预览") }
    }

    private func clearBuild() {
        built = nil
        saved = false
        notice = nil
    }

    private func choose() {
        handoff.present(kind: .characterCard, allowedExtensions: ["html", "htm"]) { _, result in
            switch result {
            case .selected(let url):
                clearBuild()
                pack = nil
                reviewed = false
                selection = Pack.Selection()
                perform {
                    let inspected = try await StoryCharacterCardArchive.shared.inspectPack(cardID: card.id, at: url)
                    try Task.checkCancellation()
                    pack = inspected
                }
            case .unsupported: notice = "请选择含静态数据块的 HTML 文件。"
            case .unavailable: notice = "文件暂不可读，请先下载到本机。"
            case .cancelled: break
            }
        }
    }

    private func build(_ pack: Pack) {
        guard reviewed else { return }
        clearBuild()
        let options = selection
        perform {
            let result = try await StoryCharacterCardArchive.shared.buildPack(pack, selection: options)
            guard !Task.isCancelled, options == selection, reviewed else { return }
            built = result
        }
    }

    private func save(_ output: Pack.Output) {
        perform {
            try await StoryCharacterCardArchive.shared.saveNewVersion(output)
            try Task.checkCancellation()
            saved = true
            notice = "新版已单独存入卡库。原卡、原卡绑定身份与已开始的故事保持原样。"
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        notice = nil
        work = Task { @MainActor in
            defer { work = nil }
            do { try await operation() }
            catch {
                guard !Task.isCancelled else { return }
                notice = (error as? Pack.Failure)?.errorDescription ?? "操作未完成。请核对原卡、配套文件和可用空间。"
            }
        }
    }
}

@MainActor
private struct StoryCardPackText: View {
    let title: String
    let text: String
    var body: some View {
        NavigationLink {
            StoryWorkshopSourceText(title: title, source: .text(text))
        } label: {
            Label(title, systemImage: "doc.text.magnifyingglass")
        }
    }
}
