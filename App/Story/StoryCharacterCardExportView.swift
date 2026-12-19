import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct StoryCharacterCardExportView: View {
    let card: StoryCardFields
    @Environment(\.dismiss) private var dismiss

    private struct Options: Equatable {
        var preserve = true
        var helper = false
        var png = false
    }

    @State private var options = Options()
    @State private var prepared: (options: Options, result: StoryCharacterCardExport)?
    @State private var failure: String?
    @State private var expanded = false
    @State private var document: StoryCardExport?
    @State private var exporting = false
    @State private var status: String?

    var body: some View {
        let selection = options
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: card.name).font(.headline)
                    Text("导出此刻表单中的角色资料，包括尚未保存的改动。原卡、对话与绑定的玩家身份保持原样。")
                    Text("不带出本机模型档案和密钥、玩家、私有知识、聊天记录、人物关系、局内世界书改动、朗读声音或脚本授权。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if card.sourceID != nil { sourceOptions }
                if let prepared, prepared.options == selection {
                    preview(prepared.result)
                } else if let failure {
                    Section { Text(failure).foregroundStyle(.red) }
                } else {
                    Section { ProgressView("正在核对导出内容…") }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("导出角色卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
        .storyAutoSheetChrome()
        .task(id: selection) { await prepare(selection) }
        .fileExporter(isPresented: $exporting, document: document, contentType: selection.png ? .png : .json,
                      defaultFilename: selection.png ? "character-card-edited.png" : "character-card.json") { result in
            document = nil
            switch result {
            case .success: status = "已导出角色卡。"
            case .failure: status = "未导出文件。"
            }
        }
    }

    private var sourceOptions: some View {
        Section {
            Toggle("保留原卡扩展", isOn: Binding(
                get: { options.preserve },
                set: { options = Options(preserve: $0, helper: false) }
            ))
            .accessibilityIdentifier("story.cast.export.originalExtensions")
            if options.preserve {
                if options.png || prepared?.result.hasPNGSource == true {
                    Toggle("保留原图，导出新版 PNG", isOn: $options.png)
                        .accessibilityIdentifier("story.cast.export.png")
                }
                Toggle("附带原卡助手脚本和数据", isOn: $options.helper)
                    .accessibilityIdentifier("story.cast.export.helper")
                if options.helper {
                    Text("脚本和插件数据可能包含私人内容。在其他应用中启用脚本可能运行其中的代码。此处只复制原卡内容，不执行脚本。")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("原卡内容")
        } footer: {
            Text(options.preserve
                 ? "保留原卡内置世界书和可用扩展。未知扩展、链接或正文可能包含私密信息和代码，请在分享前展开 JSON 核对。"
                 : "只用当前人物的文本、作者资料、开场、提示词和卡内正则生成 V3 文件，不附原卡内置世界书、助手或未知扩展。")
        }
    }

    @ViewBuilder
    private func preview(_ result: StoryCharacterCardExport) -> some View {
        Section {
            LabeledContent("格式", value: "酒馆角色卡 \(result.version) · \(result.pngData == nil ? "JSON" : "PNG")")
            LabeledContent("备选开场", value: "\(card.alternateGreetings.count) 条")
            LabeledContent("群聊开场", value: "\(card.groupOnlyGreetings?.count ?? 0) 条")
            LabeledContent("角色卡正则", value: "\(card.regexRules.filter(\.enabled).count) / \(card.regexRules.count) 启用")
            LabeledContent("原卡内置世界书", value: result.includesOriginalBook ? "已附带" : "未附带")
            LabeledContent("原卡助手数据", value: result.includesHelperData ? "已附带" : "未附带")
            if result.removedCredentialFields {
                Text("已移除可识别的凭据字段。请核对其他内容是否适合分享。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            DisclosureGroup("查看完整 JSON", isExpanded: $expanded) {
                if expanded {
                    Text(verbatim: String(decoding: result.data, as: UTF8.self))
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        } header: {
            Text("导出预览")
        } footer: {
            Text(result.pngData == nil
                 ? "JSON 不打包头像、媒体清单、PNG 图像或 CHARX 附件。需要完整原件时，可在卡库选择「导出原始文件」。"
                 : "PNG 保留原图和动画，重写角色资料，移除原有文本块和 EXIF。图像或其他附带块仍可能含有私人信息。")
        }
        Section {
            Button {
                document = StoryCardExport(result.fileData)
                exporting = true
            } label: { Label(result.pngData == nil ? "导出这份 JSON" : "导出新版 PNG", systemImage: "square.and.arrow.up") }
            .accessibilityIdentifier("story.cast.export.confirm")
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func prepare(_ selection: Options) async {
        guard !Task.isCancelled, selection == options else { return }
        prepared = nil
        failure = nil
        status = nil
        expanded = false
        do {
            let result = try await StoryCharacterCardArchive.shared.exportEditedCard(
                card, preservingOriginal: selection.preserve, includingHelperData: selection.helper, includingPNG: selection.png
            )
            guard !Task.isCancelled, selection == options else { return }
            prepared = (selection, result)
        } catch {
            guard !Task.isCancelled, selection == options else { return }
            failure = (error as? StoryCharacterCardExportError)?.errorDescription ?? "无法生成角色卡，请检查当前人物资料。"
        }
    }
}
