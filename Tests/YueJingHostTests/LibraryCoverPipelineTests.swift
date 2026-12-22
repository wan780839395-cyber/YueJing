import Foundation
import ImageIO
import ReaderDomain
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import YueJing

@MainActor
struct LibraryCoverPipelineTests {
    private func book(_ version: String = "v1") -> LibraryBook {
        LibraryBook(id: "same-file", title: "合成封面", encodingRaw: "epub", versionID: version,
                    byteCount: 1024, utf16Count: 0, format: .epub)
    }

    /// Simulate a database read that can finish even after the consumer cancels it.
    @MainActor
    private final class PausedRead {
        private var started: CheckedContinuation<Void, Never>?
        private var pending: CheckedContinuation<Data?, Never>?
        private var finished: CheckedContinuation<Void, Never>?
        private(set) var calls = 0
        private(set) var wasCancelled = false

        func read() async -> Data? {
            calls += 1
            guard calls == 1 else { return nil }
            let data = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                pending = continuation
                started?.resume()
                started = nil
            }
            wasCancelled = Task.isCancelled
            finished?.resume()
            finished = nil
            return data
        }

        func waitForRead() async {
            if calls == 0 {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    started = continuation
                }
            }
        }

        func finish(_ data: Data) async {
            await withCheckedContinuation { (completion: CheckedContinuation<Void, Never>) in
                finished = completion
                pending?.resume(returning: data)
                pending = nil
            }
        }
    }

    @Test func coverRequestsShareWorkUntilLastSubscriberLeaves() async throws {
        let cache = LibraryCoverMemoryCache()
        let read = PausedRead()
        let source = book()
        let png = try EPUBUITestFixture.makePNGData(width: 48, height: 72)
        let loader: @Sendable (String) async -> Data? = { _ in await read.read() }
        let first = Task { await cache.resolve(for: source, loader: loader) }
        await read.waitForRead()
        let second = Task { @MainActor in
            // Queue departure on the same actor so the second subscriber can register first.
            Task { @MainActor in first.cancel() }
            return await cache.resolve(for: source, loader: loader)
        }
        let abandoned = await first.value
        #expect(abandoned == nil)
        await read.finish(png)
        let image = try #require(await second.value)
        #expect(read.calls == 1 && !read.wasCancelled)
        #expect(image.cgImage?.width == 48 && image.cgImage?.height == 72)
        let warm = await cache.resolve(for: source, loader: loader)
        #expect(warm === image && read.calls == 1)

        let other = book("v2")
        let lastRead = PausedRead()
        let last = Task { await cache.resolve(for: other) { _ in await lastRead.read() } }
        await lastRead.waitForRead()
        last.cancel()
        let cancelled = await last.value
        await lastRead.finish(png)
        #expect(cancelled == nil && lastRead.wasCancelled)
        #expect(cache.image(for: other.shelfCoverKey) == nil)
    }

    @Test func coverClearRejectsLateImagesAndSeparatesVersions() async throws {
        let cache = LibraryCoverMemoryCache()
        let old = PausedRead()
        let replacement = PausedRead()
        let first = book(), second = book("v2")
        let portrait = try EPUBUITestFixture.makePNGData(width: 32, height: 48)
        let landscape = try EPUBUITestFixture.makePNGData(width: 48, height: 32)
        let loadPortrait: @Sendable (String) async -> Data? = { _ in portrait }
        let stale = Task { await cache.resolve(for: first) { _ in await old.read() } }
        await old.waitForRead()
        cache.clear()
        let cancelled = await stale.value
        #expect(cancelled == nil)

        let new = Task { await cache.resolve(for: first) { _ in await replacement.read() } }
        await replacement.waitForRead()
        await old.finish(portrait)
        let different = try #require(await cache.resolve(for: second, loader: loadPortrait))
        #expect(old.wasCancelled && cache.image(for: first.shelfCoverKey) == nil)
        await replacement.finish(landscape)
        let current = try #require(await new.value)
        #expect(current.cgImage?.width == 48 && different.cgImage?.width == 32)
        #expect(cache.image(for: "same-file:v1") === current)
        #expect(cache.image(for: "same-file:v2") === different)
        for version in 3...8 {
            _ = try #require(await cache.resolve(for: book("v\(version)"), loader: loadPortrait))
        }
        _ = await cache.resolve(for: second, loader: nil)
        _ = try #require(await cache.resolve(for: book("v9"), loader: loadPortrait))
        #expect(cache.image(for: first.shelfCoverKey) == nil)
        #expect(cache.image(for: second.shelfCoverKey) === different)
    }

    @Test func coverDecoderPreservesOrientationAndRejectsInvalidData() async throws {
        let cache = LibraryCoverMemoryCache()
        let source = book()
        let png = try EPUBUITestFixture.makePNGData(width: 960, height: 480)
        let original = try #require(UIImage(data: png)?.cgImage)
        let data = NSMutableData()
        let destinationRef = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        let destination = try #require(destinationRef)
        CGImageDestinationAddImage(destination, original, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let jpeg = data as Data

        for invalid in [Data(), Data("invalid".utf8), png + Data(count: 2 * 1024 * 1024)] {
            let rejected = await cache.resolve(for: source) { _ in invalid }
            #expect(rejected == nil && cache.image(for: source.shelfCoverKey) == nil)
        }
        let image = await cache.resolve(for: source) { _ in jpeg }
        let rotated = try #require(image)
        #expect(rotated.imageOrientation == .up)
        #expect(rotated.cgImage?.width == 256 && rotated.cgImage?.height == 512)

        let txt = LibraryBook(id: "same-file", title: "合成文本", encodingRaw: "UTF-8",
                              versionID: source.versionID, byteCount: 1024, utf16Count: 32)
        let placeholder = await cache.resolve(for: txt) { _ in
            Issue.record("Text books should never request a cover")
            return jpeg
        }
        #expect(placeholder == nil)
    }
}
