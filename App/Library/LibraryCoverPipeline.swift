import Foundation
import ImageIO
import ReaderDomain
import UIKit
import UniformTypeIdentifiers

extension LibraryBook {
    var shelfCoverKey: String { id + ":" + versionID }
}

/// Imports already store a transformed PNG thumbnail. Decode that image once, outside the UI actor.
private actor LibraryCoverDecoder {
    static let shared = LibraryCoverDecoder()

    func decode(_ data: Data) async -> UIImage? {
        guard !Task.isCancelled, !data.isEmpty, data.count <= 2 * 1024 * 1024 else { return nil }
        if let ready = storedThumbnail(data) { return ready }
        // Older covers and images with an orientation tag use the importer's validation and transform.
        guard !Task.isCancelled, let png = await EPUBCoverProcessor.shared.thumbnail(data),
              !Task.isCancelled else { return nil }
        return storedThumbnail(png)
    }

    private func storedThumbnail(_ data: Data) -> UIImage? {
        autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options),
                  let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
                  CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...512).contains(width),
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...512).contains(height),
                  (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
                  !Task.isCancelled else { return nil }
            let decodeOptions = [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                  image.width == width, image.height == height else { return nil }
            return UIImage(cgImage: image)
        }
    }
}

/// A card owns a subscription. Only the last departing card can cancel shared work.
@MainActor
final class LibraryCoverMemoryCache {
    static let shared = LibraryCoverMemoryCache()
    private let maxEntries = 8
    private var images: [String: UIImage] = [:]
    private var order: [String] = []
    private var requests: [String: Request] = [:]

    private struct Request {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<UIImage?, Never>]
    }

    /// A SwiftUI body may read a cached image without changing recency or scheduling more work.
    func image(for key: String) -> UIImage? { images[key] }

    func resolve(for book: LibraryBook, loader: (@Sendable (String) async -> Data?)?) async -> UIImage? {
        guard book.format == .epub, !Task.isCancelled else { return nil }
        let key = book.shelfCoverKey
        if let cached = images[key] {
            if order.last != key {
                order.removeAll { $0 == key }
                order.append(key)
            }
            return cached
        }
        guard let loader else { return nil }
        let subscriber = UUID()
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if requests[key] != nil {
                    requests[key]?.waiters[subscriber] = continuation
                    return
                }
                let task = Task { @MainActor [id = book.id] in
                    var image: UIImage?
                    if !Task.isCancelled, let data = await loader(id), !Task.isCancelled {
                        image = await LibraryCoverDecoder.shared.decode(data)
                    }
                    self.finish(key: key, requestID: subscriber, image: Task.isCancelled ? nil : image)
                }
                requests[key] = Request(id: subscriber, task: task, waiters: [subscriber: continuation])
            }
        } onCancel: {
            Task { @MainActor in self.cancel(key: key, subscriber: subscriber) }
        }
        return Task.isCancelled ? nil : image
    }

    private func finish(key: String, requestID: UUID, image: UIImage?) {
        // A cancelled loader can return after an eviction and a new request for the same edition.
        guard requests[key]?.id == requestID, let request = requests.removeValue(forKey: key) else { return }
        if let image {
            if order.count == maxEntries { images.removeValue(forKey: order.removeFirst()) }
            images[key] = image
            order.append(key)
        }
        for waiter in request.waiters.values { waiter.resume(returning: image) }
    }

    private func cancel(key: String, subscriber: UUID) {
        guard let waiter = requests[key]?.waiters.removeValue(forKey: subscriber) else { return }
        if requests[key]?.waiters.isEmpty == true {
            requests.removeValue(forKey: key)?.task.cancel()
        }
        waiter.resume(returning: nil)
    }

    func clear() {
        images.removeAll()
        order.removeAll()
        for request in requests.values {
            request.task.cancel()
            for waiter in request.waiters.values { waiter.resume(returning: nil) }
        }
        requests.removeAll()
    }
}
