import Foundation
import ReaderDomain
import SwiftUI
import UIKit

/// Lazy per-book cover view with pixel-safe validation and automatic typographic placeholder fallback.
@MainActor
struct LibraryBookCoverView: View {
    let book: LibraryBook
    let appearance: LibraryAppearance
    var size: CGSize = CGSize(width: LibraryAppearance.coverWidth, height: LibraryAppearance.coverHeight)
    var coverLoader: (@Sendable (String) async -> Data?)? = nil
    var resolvedCoverKey: Binding<String?>? = nil
    @State private var resolvedCover: (key: String, image: UIImage)?

    private struct LoadID: Equatable {
        let key: String
        let hasLoader: Bool
    }

    var body: some View {
        if book.format == .epub {
            let key = book.shelfCoverKey
            let current = resolvedCover.flatMap { $0.key == key ? $0.image : nil }
            artwork(current ?? LibraryCoverMemoryCache.shared.image(for: key))
                .task(id: LoadID(key: key, hasLoader: coverLoader != nil)) {
                    guard resolvedCover?.key != key else { return }
                    let image = await Self.resolveCoverImage(for: book, loader: coverLoader)
                    guard !Task.isCancelled else { return }
                    if let image {
                        resolvedCover = (key, image)
                        if resolvedCoverKey?.wrappedValue != key { resolvedCoverKey?.wrappedValue = key }
                    } else if resolvedCover != nil {
                        resolvedCover = nil
                        resolvedCoverKey?.wrappedValue = nil
                    }
                }
                .onDisappear {
                    // Lazy stacks can keep row state alive after the cover leaves the viewport.
                    if resolvedCover?.key == key { resolvedCover = nil }
                    if resolvedCoverKey?.wrappedValue == key { resolvedCoverKey?.wrappedValue = nil }
                }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        LibraryCoverPlaceholder(
            title: book.title,
            appearance: appearance,
            formatLabel: book.format == .epub ? "EPUB" : "TXT",
            size: size
        )
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func artwork(_ image: UIImage?) -> some View {
        let isLarge = size.width >= 72
        let cornerRadius = max(6, min(11, size.width * 0.13))
        if let displayed = image {
            Image(uiImage: displayed)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .leading) {
                    // Subtle physical book-spine lighting crease
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.20),
                            Color.white.opacity(0.16),
                            Color.black.opacity(0.06),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: max(6, size.width * 0.13))
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.6)
                }
                .background(alignment: .trailing) {
                    if isLarge {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(appearance.isDarkSurface ? Color.white.opacity(0.12) : Color(red: 0.96, green: 0.94, blue: 0.89))
                            .overlay {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.5)
                            }
                            .padding(.vertical, 3)
                            .offset(x: 2.5)
                    }
                }
                .shadow(color: appearance.shadow, radius: isLarge ? 9 : 4, x: 0, y: isLarge ? 5 : 2)
                .accessibilityHidden(true)
        } else {
            placeholder
        }
    }

    static func resolveCoverImage(
        for book: LibraryBook,
        loader: (@Sendable (String) async -> Data?)?
    ) async -> UIImage? {
        await LibraryCoverMemoryCache.shared.resolve(for: book, loader: loader)
    }
}
