import Foundation
import ReaderDomain
import UIKit

@MainActor
enum StoryPluginGalleryImageHost {
    static func save(_ body: [String: Any], service: LibraryService?, sessionID: UUID,
                     session: StorySession?, interactive: Bool,
                     currentPage: @MainActor () -> Bool) async -> (json: String, error: String?) {
        @MainActor func active() -> Bool {
            !Task.isCancelled && currentPage() && StoryCustomScheduledTaskStore.isMasterEnabled()
                && UIApplication.shared.applicationState == .active
        }
        guard active(), let service, let session, session.id == sessionID,
              body["session"] as? String == sessionID.uuidString,
              let encoded = body["base64"] as? String, let format = body["format"] as? String else {
            return ("null", "当前页面无法保存本局图片")
        }
        do {
            let pixels = Int(UIScreen.main.nativeBounds.width.rounded(.up))
            let image = try await StoryPluginGalleryImage.prepare(base64: encoded, format: format, previewPixels: pixels)
            try await StoryPluginGalleryImage.checkScope(session, using: service)
            guard active(), await approve(image, sessionID: sessionID, interactive: interactive), active() else {
                return ("null", "未批准保存图片")
            }
            try await StoryPluginGalleryImage.checkScope(session, using: service)
            guard active() else { return ("null", "页面已失效，未保存图片") }
            try await StoryGeneratedImageGalleryStore.shared.append(
                image.bytes, sessionID: sessionID, scene: image.scene,
                prompt: StoryPluginGalleryImage.label, basePrompt: "", styleID: StoryPluginGalleryImage.styleID,
                previousID: nil
            )
            // The caller already owns the supplied image. Do not expose a native
            // URL, record ID, file name, other image or the gallery index.
            return (StoryTavernBrowserRuntime.payload(["saved": true, "mime": image.mime] as [String: Any]), nil)
        } catch StoryPluginGalleryImage.Failure.format {
            return ("null", "本局图库仅支持 PNG、JPEG、WebP 和 GIF 图片")
        } catch StoryPluginGalleryImage.Failure.invalid {
            return ("null", "图片无效或与标注格式不符，未保存")
        } catch {
            return ("null", "图片未能保存，请检查本局是否仍有效")
        }
    }

    private static func approve(_ image: StoryPluginGalleryImage, sessionID: UUID, interactive: Bool) async -> Bool {
        if StoryTavernOpenPermissions.isEnabled() {
            return !Task.isCancelled
        }
        guard let preview = UIImage(data: image.previewPNG) else { return false }
        let size = ByteCountFormatter.string(fromByteCount: Int64(image.bytes.count), countStyle: .file)
        var message = "\(image.mime) · \(image.width) × \(image.height) · \(size)"
        if image.frames > 1 { message += "\n图片含 \(image.frames) 帧，预览仅显示第一帧。" }
        message += """


        仅在本局图库新增一份原图，保留图片内的元数据。不关联消息、不覆盖已有图片，不会上传到酒馆。

        插件可继续用自己提供的图片生成 data URL。依赖服务器文件路径的附件功能仍可能失败，图库副本会保留。
        """
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: requestID, sessionID: sessionID, presentWhenInteractive: interactive,
                    title: "将这张图保存到本局图库？", message: message, kind: .imageCopy,
                    defaultInput: "", okTitle: "保存此图", cancelTitle: "拒绝", imagePreview: preview
                ) { approved, _ in continuation.resume(returning: approved) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(requestID) }
        }
    }
}
