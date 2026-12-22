import ReaderDomain
import SafariServices
import SwiftUI

/// The original website has no local script bridge. Opening it never uploads a
/// conversation or attempts to authenticate on the user's behalf.
struct StoryTavernServerCard: View {
    let appearance: LibraryAppearance
    @State private var draft = ""
    @State private var target: StoryTavernServerAddress?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text("连接你自己运行的 SillyTavern，在独立网页中使用服务器上的原版界面与插件。可用功能和模型费用由该服务器决定。")
                TextField("https://你的服务器地址", text: $draft)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.URL)
                    .padding(10)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("酒馆服务器地址")
                    .accessibilityIdentifier("story.tavern.server.address")
                let address = StoryTavernServerAddress(draft)
                if let address {
                    Text(verbatim: address.url.absoluteString)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    if address.usesHTTP {
                        Text("HTTP 连接没有加密，请只在可信网络中使用。")
                            .foregroundStyle(appearance.sealAccent)
                    }
                } else if !draft.isEmpty {
                    Text("请输入完整的 HTTP 或 HTTPS 站点地址。不要在地址中填写账号、密码、查询参数或密钥。")
                        .foregroundStyle(appearance.sealAccent)
                }
                Button {
                    target = address
                } label: {
                    Label("在独立网页打开酒馆", systemImage: "safari")
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(AppControlButtonStyle(foreground: appearance.accent, surface: appearance.accentSoft, cornerRadius: 12))
                .disabled(address == nil)
                .accessibilityIdentifier("story.tavern.server.open")

                Text("阅境不会自动传入本地聊天、脚本变量或模型密钥。需要登录时请在原站完成。")
                Divider()
                Text("用 JSONL 接续对话").font(.subheadline.weight(.semibold))
                Text("将本局带到酒馆，可在剧场的「更多创作方式」中选「导出酒馆聊天」，再到原站手动导入。回到阅境时，从酒馆导出聊天，在故事大厅选「导入聊天」。")
                Text("聊天文件含对话原文，请在分享前核对内容和接收方。")
                    .foregroundStyle(appearance.secondary)
            }
            .font(.footnote)
            .padding(.top, 10)
        } label: {
            Label("连接自己的 SillyTavern", systemImage: "network")
                .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 16))
        .sheet(item: $target) { address in
            StoryTavernServerBrowser(address: address)
                .ignoresSafeArea()
        }
    }
}

private struct StoryTavernServerBrowser: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let address: StoryTavernServerAddress
    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let dismiss: DismissAction
        init(_ dismiss: DismissAction) { self.dismiss = dismiss }
        nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            Task { @MainActor [weak self] in self?.dismiss() }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(dismiss) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: address.url)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
