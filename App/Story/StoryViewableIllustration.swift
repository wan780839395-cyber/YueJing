import SwiftUI
import UIKit

/// A vertical reader negotiates cell heights repeatedly. Fitting a portrait
/// into the temporary height offered by a stack can shrink it to one side.
/// Only the available inner width and the actual aspect determine this row.
struct StoryIllustrationWidthLayout: Layout {
    let aspect: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            width = proposed
        } else {
            width = subviews.first?.sizeThatFits(.unspecified).width ?? 0
        }
        return CGSize(width: width, height: aspect > 0 && aspect.isFinite ? width / aspect : width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for content in subviews {
            content.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// The full-screen route owns only an already-decoded image, never a generation task.
struct StoryViewableIllustration: View {
    let image: UIImage
    let cornerRadius: CGFloat
    var fullImageURL: URL? = nil
    var openAccessibilityID: String = "story.illustration.open"
    @State private var presenting = false

    var body: some View {
        Button { presenting = true } label: {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看大图")
        .accessibilityIdentifier(openAccessibilityID)
        .fullScreenCover(isPresented: $presenting) {
            StoryFullScreenImageViewer(image: image, fullImageURL: fullImageURL, onDismiss: { presenting = false })
        }
    }
}

/// Reusable full-screen pinch-to-zoom viewer for any decoded `UIImage` (scene illustrations, 3D character portraits).
@MainActor
struct StoryFullScreenImageViewer: View {
    let image: UIImage
    var fullImageURL: URL? = nil
    let onDismiss: () -> Void
    @State private var fullResolutionImage: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            IllustrationZoomView(image: fullResolutionImage ?? image, onDismiss: onDismiss)
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.headline)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white).background(.black.opacity(0.65), in: Circle())
            }
            .padding(12).accessibilityLabel("关闭大图")
            .accessibilityIdentifier("story.illustration.close")
        }
        .accessibilityAction(.escape, onDismiss)
        .task(id: fullImageURL) {
            guard let path = fullImageURL?.path else { return }
            let loaded = await StoryLocalImageCache.shared.loadFullImage(path: path)
            if !Task.isCancelled, let loaded {
                fullResolutionImage = loaded
            }
        }
    }
}

private struct IllustrationZoomView: UIViewRepresentable {
    let image: UIImage
    let onDismiss: () -> Void
    func makeUIView(context: Context) -> Canvas { Canvas(frame: .zero) }
    func updateUIView(_ view: Canvas, context: Context) {
        view.onDismiss = onDismiss
        guard view.picture.image !== image else { return }
        view.picture.image = image
        view.lastSize = .zero
        view.setNeedsLayout()
    }

    final class Canvas: UIScrollView, UIScrollViewDelegate {
        var onDismiss: (() -> Void)?
        private var beganAtMinimum = false
        private var noZoomGesture: Bool {
            zoomScale == minimumZoomScale && !isZooming && !isZoomBouncing && (pinchGestureRecognizer?.numberOfTouches ?? 0) < 2
        }
        @objc private func swipeDown(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                beganAtMinimum = noZoomGesture && pan.numberOfTouches == 1
            case .changed:
                if !noZoomGesture || pan.numberOfTouches > 1 { beganAtMinimum = false }
            case .ended:
                defer { beganAtMinimum = false }
                let delta = pan.translation(in: self)
                guard beganAtMinimum, noZoomGesture, delta.y >= 72, delta.y > abs(delta.x) * 1.5 else { return }
                onDismiss?()
            default: beganAtMinimum = false
            }
        }
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { beganAtMinimum = false }
        let picture = UIImageView()
        var lastSize = CGSize.zero
        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            minimumZoomScale = 1
            maximumZoomScale = 5
            alwaysBounceVertical = true
            panGestureRecognizer.addTarget(self, action: #selector(swipeDown(_:)))
            addSubview(picture)
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = "剧情插画"
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }
        required init?(coder: NSCoder) { return nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            let size = bounds.size
            guard size != lastSize, size.width > 0, size.height > 0,
                  let source = picture.image?.size, source.width > 0, source.height > 0 else { return }
            lastSize = size
            setZoomScale(1, animated: false)
            let fit = min(size.width / source.width, size.height / source.height)
            picture.frame = CGRect(origin: .zero, size: CGSize(width: source.width * fit, height: source.height * fit))
            contentSize = picture.frame.size
            centerPicture()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }
        private func centerPicture() {
            let x = max(0, (bounds.width - picture.frame.width) / 2)
            let y = max(0, (bounds.height - picture.frame.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture() }
        @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > minimumZoomScale { setZoomScale(minimumZoomScale, animated: true); return }
            let point = tap.location(in: picture)
            let width = bounds.width / 2.5, height = bounds.height / 2.5
            zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height), animated: true)
        }
    }
}
