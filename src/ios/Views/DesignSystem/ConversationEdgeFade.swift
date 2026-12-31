import SwiftUI
import UIKit

/// The home and conversation bars supply their own variable blur. Keep
/// automatic scroll-edge treatments out of these lists, including during
/// interactive navigation, without changing system bars on other pages.
struct ConversationScrollEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: [.top, .bottom])
        } else {
            content
        }
    }
}

/// A masked material backdrop for pinned controls.
struct ConversationEdgeFade: View {
    enum Edge { case top, bottom }
    let edge: Edge
    var overlap: CGFloat = ConversationChromeGeometry.overlap
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                // Keep the solid accessibility background inside the bar.
                PsycheColors.bgCanvas
            } else {
                EdgeBlur(edge: edge, overlap: overlap)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(edge == .top ? .bottom : .top, -overlap)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct EdgeBlur: UIViewRepresentable {
        let edge: Edge
        let overlap: CGFloat

        func makeUIView(context: Context) -> PsycheVariableBlurView {
            PsycheVariableBlurView(edge: edge, overlap: overlap)
        }

        func updateUIView(_ view: PsycheVariableBlurView, context: Context) {}
    }
}

struct ConversationBottomFade: View {
    var body: some View {
        ConversationEdgeFade(edge: .bottom)
            .ignoresSafeArea(.container, edges: .bottom)
    }
}

/// Give UIKit a real, fixed-size hit target above the scrolling view. The
/// fade only changes the button, never the alignment frame or its padding.
struct ConversationJumpButton: UIViewRepresentable {
    let visible: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Control: UIButton {
        var action: (() -> Void)?
        var showing = false
        // The glass is 34 pt. The surrounding transparent button owns all
        // 44 pt, including the area just outside the visible rim.
        let face = UIButton(type: .system)

        override func layoutSubviews() {
            super.layoutSubviews()
            // The 44 pt hit target extends inwards. The visible rim shares the
            // composer's trailing edge throughout the keyboard transition.
            let diameter: CGFloat = 34
            let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.minX : bounds.maxX - diameter
            face.frame = CGRect(x: x, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
        }

        override var isHighlighted: Bool {
            didSet { face.isHighlighted = isHighlighted }
        }

        func setShowing(_ visible: Bool, animated: Bool) {
            guard showing != visible else { return }
            showing = visible
            if visible {
                isHidden = false
                isAccessibilityElement = true
                isUserInteractionEnabled = true
            }
            // Stay above UIKit's hit-test alpha cutoff until the fade ends.
            UIView.animate(withDuration: animated ? 0.20 : 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
                self.alpha = visible ? 1 : 0.02
            } completion: { [weak self] finished in
                guard let self, finished, !self.showing else { return }
                self.isHidden = true
                self.isAccessibilityElement = false
                self.isUserInteractionEnabled = false
            }
        }
    }

    func makeUIView(context: Context) -> Control {
        let button = Control(frame: .zero)
        var style: UIButton.Configuration
        if #available(iOS 26.0, *) {
            style = .glass()
        } else {
            style = .filled()
            style.baseBackgroundColor = .secondarySystemBackground
        }
        style.contentInsets = .zero
        style.cornerStyle = .capsule
        style.baseForegroundColor = .label
        style.buttonSize = .small
        style.image = PsycheIcon.arrowDown.uiImage(pointSize: PsycheIconMetrics.badge)
        button.face.configuration = style
        button.face.isUserInteractionEnabled = false
        button.face.isAccessibilityElement = false
        button.addSubview(button.face)
        button.accessibilityLabel = AppLocalized("Jump to latest message")
        button.accessibilityIdentifier = "chat.jumpToLatest"
        button.alpha = 0.02
        button.isHidden = true
        button.isAccessibilityElement = false
        button.isUserInteractionEnabled = false
        button.addAction(UIAction { [weak button] _ in button?.action?() }, for: .primaryActionTriggered)
        return button
    }

    func updateUIView(_ button: Control, context: Context) {
        button.action = action
        button.setShowing(visible, animated: !reduceMotion)
    }

    static func dismantleUIView(_ button: Control, coordinator: ()) {
        button.action = nil
    }
}

/// Move two adjacent windows on the render server. The list only lays out
/// the destination, never the rows between it and the outgoing viewport.
@MainActor
final class ConversationScrollAnimator {
    private static let animationKey = "psyche.jumpToLatest"
    private weak var scrollView: UIScrollView?
    private var outgoing: UIView?
    private var startY: CGFloat = 0
    private var startTime: CFTimeInterval = 0
    private var motion: ConversationJumpMotion?

    var isRunning: Bool { motion != nil }

    static func stopUserScrolling(in view: UIScrollView) {
        if view.isTracking || view.isDragging {
            let pan = view.panGestureRecognizer
            pan.isEnabled = false
            pan.isEnabled = true
        }
        if view.isDecelerating {
            view.setContentOffset(view.contentOffset, animated: false)
        }
    }

    func start(in view: UIScrollView, replacingContent: (() -> Void)? = nil,
               destination: () -> CGFloat, completion: @escaping () -> Void) {
        cancel()
        Self.stopUserScrolling(in: view)
        startY = view.contentOffset.y
        let distance = replacingContent == nil ? destination() - startY : view.bounds.height
        let initial = ConversationJumpMotion(distance: distance, viewport: view.bounds.height,
                                             reduceMotion: UIAccessibility.isReduceMotionEnabled)
        let animate = distance > 0 && initial.duration > 0 && view.window != nil
        let snapshot = animate ? view.snapshotView(afterScreenUpdates: false) : nil
        scrollView = view
        motion = initial
        if let replacingContent {
            UIView.performWithoutAnimation {
                replacingContent()
                view.layoutIfNeeded()
            }
        }
        land(view, destination: destination)
        guard isRunning else { return }

        let delta = replacingContent == nil ? view.contentOffset.y - startY : view.bounds.height
        let jump = ConversationJumpMotion(distance: delta, viewport: view.bounds.height, reduceMotion: false)
        guard delta > 0, jump.duration > 0, let snapshot,
              let window = view.window, let parent = view.superview else {
            cancel()
            completion()
            return
        }
        if replacingContent != nil { startY = view.contentOffset.y - jump.travel }

        // On a short jump the screens overlap. Retain only the top strip
        // that actually leaves, so transparent message cells never double.
        let viewport = UIView(frame: view.frame)
        viewport.clipsToBounds = true
        viewport.isUserInteractionEnabled = false
        viewport.accessibilityElementsHidden = true
        let strip = UIView(frame: CGRect(x: 0, y: -jump.travel, width: viewport.bounds.width, height: jump.travel))
        strip.clipsToBounds = true
        snapshot.frame = viewport.bounds
        strip.addSubview(snapshot)
        viewport.addSubview(strip)
        parent.insertSubview(viewport, aboveSubview: view)
        outgoing = viewport
        motion = jump

        // Both layers get the same additive offset. The live scroll view
        // keeps its final bounds, gestures and cell layout throughout.
        let slide = CASpringAnimation(keyPath: "position.y")
        let omega = CGFloat(ConversationJumpMotion.angularFrequency)
        slide.mass = 1
        slide.stiffness = omega * omega
        slide.damping = 2 * omega
        slide.duration = ConversationJumpMotion.naturalDuration
        slide.speed = Float(slide.duration / jump.duration)
        slide.isAdditive = true
        slide.fromValue = jump.travel
        slide.toValue = 0
        let refresh = Float(window.screen.maximumFramesPerSecond)
        slide.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refresh), maximum: refresh, preferred: refresh)

        ChatScrollActivity.noteMoving()
        startTime = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak viewport] in
            MainActor.assumeIsolated {
                guard let viewport else { return }
                viewport.removeFromSuperview()
                guard let self, self.outgoing === viewport else { return }
                self.outgoing = nil
                self.scrollView = nil
                self.motion = nil
                completion()
            }
        }
        strip.layer.add(slide, forKey: Self.animationKey)
        view.layer.add(slide, forKey: Self.animationKey)
        CATransaction.commit()
    }

    private func land(_ view: UIScrollView, destination: () -> CGFloat) {
        UIView.performWithoutAnimation {
            // Self-sizing the last visible rows may refine the bottom once.
            for _ in 0..<2 {
                let y = destination()
                guard abs(y - view.contentOffset.y) > 0.5 else { break }
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
                view.layoutIfNeeded()
            }
        }
    }

    func cancel() {
        let viewport = outgoing
        outgoing = nil
        if let view = scrollView {
            if var jump = motion, viewport != nil, view.isDragging || view.isTracking {
                // Keep the screen under the finger. For disjoint ranges
                // choose the window occupying most of the viewport.
                let offset = view.layer.presentation().map { $0.position.y - view.layer.position.y }
                    ?? jump.advance(from: jump.travel, to: 0, elapsed: CACurrentMediaTime() - startTime)
                let remaining = min(jump.travel, max(0, offset))
                let anchor = remaining > jump.travel / 2 ? startY + jump.travel : view.contentOffset.y
                let y = max(-view.adjustedContentInset.top, anchor - remaining)
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
            }
            view.layer.removeAnimation(forKey: Self.animationKey)
        }
        viewport?.removeFromSuperview()
        scrollView = nil
        motion = nil
    }
}

/// A continuous blur profile applied by UIKit to the content behind this view.
final class PsycheVariableBlurView: UIVisualEffectView {
    // The home header and composer fade across a fraction of their height.
    private static let headerMask = makeMask(edge: .top)
    private static let composerMask = makeMask(edge: .bottom)

    private static func makeMask(edge: ConversationEdgeFade.Edge, headerOverlap: CGFloat? = nil) -> UIImage {
        // A chat header can grow with the safe area and banners. Stretch only
        // the solid part, so text has fully faded by the bottom of the controls.
        let size = CGSize(width: 1, height: headerOverlap.map { $0 + 2 } ?? 512)
        let format = UIGraphicsImageRendererFormat()
        if headerOverlap == nil { format.scale = 1 }
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            // Smoothstep keeps the clear edge free of a visible seam.
            let samples: [CGFloat] = (0...16).map { CGFloat($0) / 16 }
            let colors = samples.map { t in
                UIColor(white: 0, alpha: t * t * (3 - 2 * t)).cgColor
            }
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                            colors: colors as CFArray, locations: samples) else { return }
            let startY = edge == .top ? size.height : 0
            let distance = headerOverlap ?? size.height * 0.65
            let endY = startY + (edge == .top ? -distance : distance)
            context.cgContext.drawLinearGradient(gradient, start: CGPoint(x: 0, y: startY),
                                                 end: CGPoint(x: 0, y: endY), options: .drawsAfterEndLocation)
        }
        guard let headerOverlap else { return image }
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: 1, left: 0, bottom: headerOverlap, right: 0),
                                    resizingMode: .stretch)
    }

    private let edgeMask: UIImageView

    init(edge: ConversationEdgeFade.Edge, overlap: CGFloat = 0) {
        let chatHeader = edge == .top && overlap > 0
        let image = chatHeader ? Self.makeMask(edge: .top, headerOverlap: overlap)
                               : (edge == .top ? Self.headerMask : Self.composerMask)
        edgeMask = UIImageView(image: image)
        super.init(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        // Cover the gaps between the glass controls as well as their labels.
        contentView.backgroundColor = UIColor { traits in
            let canvas = PsycheUIColors.bgCanvas.resolvedColor(with: traits)
            if chatHeader {
                return canvas.withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.98 : 0.90)
            }
            guard traits.userInterfaceStyle == .dark else { return .clear }
            return canvas.withAlphaComponent(0.94)
        }
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(edge:)") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if mask == nil || edgeMask.frame != bounds {
            edgeMask.frame = bounds
            mask = edgeMask
        }
    }
}
