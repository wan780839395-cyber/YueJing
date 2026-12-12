import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bytes proposed by a plugin. No storage path, file name, scene number or
/// speaker is ever accepted from the page. The native review displays these
/// same bytes and the existing gallery allocates a fresh file on approval.
public struct StoryPluginGalleryImage: Sendable {
    public enum Failure: Error { case format, invalid, stale }
    public let bytes: Data
    public let previewPNG: Data
    public let mime: String
    public let width: Int
    public let height: Int
    public let frames: Int
    public let scene = StoryIllustrationScene(source: nil, slot: "plugin-copy-" + UUID().uuidString,
                                              originalPrompt: "")
    public static let styleID = "plugin-image-copy"
    public static let label = "插件保存的本局图片"

    /// The display size is used only for the confirmation thumbnail. There is
    /// no resampling, re-encoding or format conversion of the gallery copy.
    public static func prepare(base64: String, format: String, previewPixels: Int) async throws -> Self {
        try Task.checkCancellation()
        let mime: String
        switch format.lowercased() {
        case "jpg", "jpeg": mime = "image/jpeg"
        case "png": mime = "image/png"
        case "webp": mime = "image/webp"
        case "gif": mime = "image/gif"
        default: throw Failure.format
        }
        guard previewPixels > 0, let data = Data(base64Encoded: base64), !data.isEmpty,
              data.base64EncodedString().utf8.elementsEqual(base64.utf8) else { throw Failure.invalid }
        if mime == "image/png" {
            do { try StoryTavernCardParser.validatePNGStructure(data) }
            catch is CancellationError { throw CancellationError() }
            catch { throw Failure.invalid }
        }
        try Task.checkCancellation()
        return try autoreleasepool {
            let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary),
                  let type = CGImageSourceGetType(source), type as String == UTType(mimeType: mime)?.identifier,
                  CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
                  let fields = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = fields[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = fields[kCGImagePropertyPixelHeight] as? Int, height > 0 else { throw Failure.invalid }
            let settings: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: previewPixels, kCGImageSourceShouldCacheImmediately: true
            ]
            let preview = NSMutableData()
            guard let first = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                  let target = CGImageDestinationCreateWithData(preview, UTType.png.identifier as CFString, 1, nil) else {
                throw Failure.invalid
            }
            CGImageDestinationAddImage(target, first, nil)
            guard CGImageDestinationFinalize(target), preview.length > 0 else { throw Failure.invalid }
            try Task.checkCancellation()
            return Self(bytes: data, previewPNG: preview as Data, mime: mime, width: width, height: height,
                        frames: CGImageSourceGetCount(source))
        }
    }

    public static func checkScope(_ session: StorySession, using service: LibraryService) async throws {
        try Task.checkCancellation()
        let current = try await service.store.storyCastSnapshot(session.id)
        guard session.isSameCast(as: current), session.bookID == current.bookID,
              session.versionID == current.versionID else { throw Failure.stale }
    }
}

public extension StoryImageGalleryRecord {
    var isPluginImageCopy: Bool {
        styleID == StoryPluginGalleryImage.styleID && scene?.source == nil &&
            scene?.slot.hasPrefix("plugin-copy-") == true
    }
}
