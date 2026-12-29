import SwiftUI
import UIKit

/// A thumbnail is supplied by the host, so large files never decode in the row.
struct PsycheMediaTile: View {
    let thumbnail: Image
    let label: Text
    var size: CGFloat = 84
    var remove: (() -> Void)? = nil
    let open: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: open) {
                thumbnail.resizable().scaledToFill()
                    .frame(width: size, height: size)
                    .background(PsycheColors.bgCodeBlock)
                    .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
                    .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(label)
            if let remove {
                PsycheIconButton(icon: .close, label: Text("Remove") + Text(" ") + label,
                                 emphasis: .glass, side: PsycheControlHeight.sm,
                                 iconSize: PsycheIconMetrics.inline, action: remove)
            }
        }
    }
}

/// A local, full-screen still image. URLs, permissions and sharing are host concerns.
struct PsycheMediaViewer: View {
    let image: UIImage
    let title: Text
    let description: Text
    @Environment(\.dismiss) private var dismiss
    @Environment(\.psycheReduceMotion) private var reduceMotion
    @State private var zoomed = false

    var body: some View {
        VStack(spacing: 0) {
            PsycheBar(title: title) {
                PsycheIconButton(icon: .close, label: Text("Close")) { dismiss() }
            } trailing: {
                PsycheIconButton(icon: zoomed ? .collapse : .expand,
                                 label: zoomed ? Text("Fit to screen") : Text("Zoom in")) {
                    zoomed.toggle()
                }
            }
            PsycheZoomCanvas(image: image, reduceMotion: reduceMotion, zoomed: $zoomed)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(description).accessibilityAddTraits(.isImage)
            description.font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textSecondary).multilineTextAlignment(.center)
                .padding(PsycheSpacing.lg).accessibilityHidden(true)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .accessibilityAction(.escape) { dismiss() }
    }
}

private struct PsycheZoomCanvas: UIViewRepresentable {
    let image: UIImage
    let reduceMotion: Bool
    @Binding var zoomed: Bool

    func makeUIView(context: Context) -> CanvasView { CanvasView() }

    func updateUIView(_ view: CanvasView, context: Context) {
        view.update = { zoomed = $0 }
        view.reduceMotion = reduceMotion
        if view.picture.image !== image {
            view.picture.image = image
            view.lastSize = .zero
            view.setNeedsLayout()
        }
        if (view.zoomScale > 1.01) != zoomed && !view.isZooming && !view.isZoomBouncing {
            view.setZoomScale(zoomed ? 2.5 : 1, animated: !reduceMotion)
        }
    }

    final class CanvasView: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        var update: ((Bool) -> Void)?
        var reduceMotion = false
        var lastSize = CGSize.zero

        init() {
            super.init(frame: .zero)
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            maximumZoomScale = 5
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
            delegate = self
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggle(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.height > 0,
                  let size = picture.image?.size, size.width > 0, size.height > 0 else { return }
            if lastSize != bounds.size {
                lastSize = bounds.size
                let ratio = min(bounds.width / size.width, bounds.height / size.height)
                let fitted = CGSize(width: size.width * ratio, height: size.height * ratio)
                picture.bounds = CGRect(origin: .zero, size: fitted)
                picture.center = CGPoint(x: fitted.width * zoomScale / 2, y: fitted.height * zoomScale / 2)
                contentSize = picture.frame.size
            }
            let x = max(0, (bounds.width - contentSize.width) / 2)
            let y = max(0, (bounds.height - contentSize.height) / 2)
            let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != inset { contentInset = inset }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            update?(scale > 1.01)
        }

        @objc private func toggle(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1.01 {
                setZoomScale(1, animated: !reduceMotion)
            } else {
                let target = tap.location(in: picture)
                let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
                zoom(to: CGRect(x: target.x - size.width / 2, y: target.y - size.height / 2,
                                width: size.width, height: size.height), animated: !reduceMotion)
            }
            if reduceMotion { update?(zoomScale > 1.01) }
        }
    }
}
