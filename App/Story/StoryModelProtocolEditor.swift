import ReaderDomain
import SwiftUI

@MainActor
struct StoryModelProtocolEditor: View {
    let appearance: LibraryAppearance
    @Binding var settings: StoryModelProtocolSettings
    @State private var showStops = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StoryFittingRow(spacing: 14) {
                Label("请求协议", systemImage: "arrow.left.arrow.right")
                    .font(LibraryAppearance.bookTitleFont)
                Picker("请求协议", selection: $settings.kind) {
                    ForEach(StoryModelProtocol.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                .accessibilityIdentifier("story.model.protocol")
            }
            ZStack(alignment: .leading) {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .yueRevealTransition()
                    .id(settings.kind)
            }
            .yueMotion(value: settings.kind)
            if settings.kind == .gemini {
                Text("Gemini 原生不会发送 OpenAI 的思考强度参数。切回原协议后保留原选择。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            } else {
                StoryFittingRow(spacing: 14) {
                    Text("思考强度").font(.subheadline.weight(.medium))
                    Picker("思考强度", selection: $settings.reasoningEffort) {
                        Text("跟随预设").tag(nil as StoryReasoningEffort?)
                        ForEach(StoryReasoningEffort.allCases, id: \.self) { effort in
                            Text(effort.title).tag(Optional(effort))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                    .accessibilityIdentifier("story.model.reasoningEffort")
                }
                Text(effortHint)
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settings.kind == .text {
                VStack(alignment: .leading, spacing: 9) { templateEditor }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Divider()
            DisclosureGroup("自定义停词 · \(settings.stopSequences.filter { !$0.isEmpty }.count)", isExpanded: $showStops) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("每项是一段原样匹配的文字，可以换行。空项忽略。文字区分大小写，和预设中的停词合并后发送。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                    ForEach(settings.stopSequences.indices, id: \.self) { index in
                        HStack(alignment: .center) {
                            textField("停词 \(index + 1)", text: stop(at: index))
                            Button {
                                if settings.stopSequences.indices.contains(index) {
                                    settings.stopSequences.remove(at: index)
                                }
                            } label: {
                                Image(systemName: "minus.circle").frame(width: 44, height: 44)
                            }
                            .buttonStyle(YuePressStyle())
                            .foregroundStyle(appearance.sealAccent)
                            .accessibilityLabel("移除停词 \(index + 1)")
                        }
                    }
                    Button {
                        settings.stopSequences.append("")
                    } label: {
                        Label("添加停词", systemImage: "plus").frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .font(.subheadline)
            .accessibilityIdentifier("story.model.stopSequences")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: showStops, radius: 16)
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
    }

    private var effortHint: String {
        let behavior: String
        switch settings.reasoningEffort {
        case nil: behavior = "由预设和发送前脚本决定是否传递思考强度。"
        case .providerDefault: behavior = "发送时省略 reasoning_effort，由渠道决定。"
        case let effort?: behavior = "即使预设或脚本改写，最终也会发送 reasoning_effort = \(effort.rawValue)。请确认渠道支持。"
        }
        return behavior + "只调整模型参数，思维链显示和预设里的思考提示词保持原样。"
    }

    private var hint: String {
        switch settings.kind {
        case .chat:
            return "发送 messages，可用工具调用。域名或 /v1 会补全 /chat/completions。停词由服务端处理。"
        case .text:
            return "向 /completions 发送单段 prompt。模板会处理每条消息并添加回复前缀。停词也在本机匹配。此协议不接收工具调用或聊天插件的网络拦截。"
        case .gemini:
            return "填写 HTTPS 域名或 /v1beta 基址，模型名无需 models/。按流式开关选择 streamGenerateContent 或 generateContent。密钥只放在请求头。支持原生函数调用，聊天插件的网络拦截不会介入。"
        }
    }

    @ViewBuilder private var templateEditor: some View {
        Picker("提示模板", selection: $settings.template) {
            ForEach(StoryTextTemplate.allCases, id: \.self) { value in
                Text(value.title).tag(value)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("story.model.textTemplate")
        if settings.template == .custom {
            Text("{{role}} 表示 system、user 或 assistant，{{content}} 表示消息正文。请在模板中保留分隔符或换行。")
                .font(.caption).foregroundStyle(appearance.secondary)
            Text("每条消息").font(.caption.bold())
            textField("{{role}}: {{content}}", text: $settings.lineFormat)
            Text("最后追加的回复前缀").font(.caption.bold())
            textField("可留空", text: $settings.responsePrefix)
            if let issue = settings.issue {
                Text(issue).font(.caption).foregroundStyle(appearance.sealAccent)
            }
        } else {
            Toggle("使用模板停词", isOn: $settings.includeTemplateStops)
                .font(.subheadline)
            if settings.includeTemplateStops {
                Text(verbatim: settings.template.stops.map { $0.debugDescription }.joined(separator: "、"))
                    .font(.caption.monospaced())
                    .foregroundStyle(appearance.secondary)
            }
        }
    }

    private func textField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.callout.monospaced())
            .padding(9)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
    }

    private func stop(at index: Int) -> Binding<String> {
        Binding(get: {
            settings.stopSequences.indices.contains(index) ? settings.stopSequences[index] : ""
        }, set: { value in
            if settings.stopSequences.indices.contains(index) { settings.stopSequences[index] = value }
        })
    }
}

@MainActor
struct StoryModelWirePreview: View {
    let draft: StoryGenerationDraft
    let appearance: LibraryAppearance
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(draft.modelProtocolSettings.kind.title, systemImage: "doc.text")
                .font(LibraryAppearance.bookTitleFont)
            if let effort = draft.modelProtocolSettings.reasoningEffort {
                Text(effort == .providerDefault ? "思考强度跟随渠道，发送时省略该参数。" :
                    "思考强度 · \(effort.title)，发送时优先使用本机选择。")
                    .font(.footnote.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(description)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                expanded = true
            } label: {
                Label("查看首个请求的 JSON · \(draft.modelRequestBytes) 字节", systemImage: "doc.text.magnifyingglass")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            .sheet(isPresented: $expanded) {
                StoryWireRequestSheet(draft: draft)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: expanded, radius: 16)
        .accessibilityIdentifier("story.model.wirePreview")
    }

    private var description: String {
        switch draft.modelProtocolSettings.kind {
        case .chat:
            return "显示提交给聊天接口的首份消息与参数。已授权插件可能在发出前修改请求，工具续调另行生成。"
        case .text:
            return "下方消息经「\(draft.modelProtocolSettings.template.title)」模板合成 prompt。消息估算不含模板开销，请核对换行、回复前缀和停词。"
        case .gemini:
            return "开头的系统消息放入 systemInstruction，历史内的系统提示保留原位置并标为 [System]。已启用的工具转换为原生函数声明。工具返回值只在后续请求中追加。"
        }
    }
}

/// Decode only after the player explicitly opens the private wire payload.
/// Keep its exact bytes separate from the per-message display excerpts.
@MainActor
private struct StoryWireRequestSheet: View {
    let draft: StoryGenerationDraft
    @State private var document: String?

    var body: some View {
        VStack(spacing: 0) {
            if let document {
                StoryLongTextSheet(title: "首个请求的 JSON", text: document, monospaced: true)
            } else {
                ProgressView("正在读取请求…")
            }
        }
        .task(id: draft.id) {
            document = nil
            let source = await Self.read(draft)
            guard !Task.isCancelled else { return }
            document = source
        }
    }

    private nonisolated static func read(_ draft: StoryGenerationDraft) async -> String {
        draft.modelRequestJSON
    }
}
