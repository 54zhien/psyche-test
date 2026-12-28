import UIKit

/// The two transcripts have different row renderers, but share the same
/// moving bottom edge. SwiftUI owns keyboard avoidance and the composer.
/// Give UIKit the *visible* viewport during the transition, not the final
/// height followed by another animation of the scroll offset.
@MainActor
final class ConversationViewport: UIView {
    weak var composer: ComposerAttachmentPanel? {
        didSet { composer?.viewport = self }
    }
    private(set) var selectionTap: ConversationSelectionTap?
    private weak var list: UIScrollView?
    var didResize: (() -> Void)?

    private var link: CADisplayLink?
    private var deadline: CFTimeInterval = 0
    private var applying = false
    private var lastHeight: CGFloat = 0
    var isFollowingKeyboard: Bool { link != nil }

    func install(_ scrollView: UIScrollView) {
        list = scrollView
        selectionTap = ConversationSelectionTap(in: scrollView)
        scrollView.autoresizingMask = []
        addSubview(scrollView)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardChanged(_:)),
                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(stopFollowing),
                           name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopFollowing() }
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let window, window.isKeyWindow, let list, list.bounds.height > 0,
              composer?.surfaceView?.window === window,
              note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false else { return }
        if let screen = note.object as? UIScreen, screen !== window.screen { return }
        let seconds = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
        guard seconds > 0, !UIAccessibility.isReduceMotionEnabled else {
            stopFollowing()
            return
        }
        followComposer(for: seconds)
    }

    func followComposer(for seconds: TimeInterval) {
        guard let window, let list, list.bounds.height > 0,
              !UIAccessibility.isReduceMotionEnabled else { return }
        list.layer.removeAnimation(forKey: "composerShrinkGlide")
        // Duration bounds the sampling window only. A second notification
        // (IME candidates, quick reversal) extends it without restarting motion.
        deadline = max(deadline, CACurrentMediaTime() + seconds + 0.12)
        guard link == nil else { return }
        let driver = CADisplayLink(target: self, selector: #selector(displayFrame))
        let hz = Float(window.screen.maximumFramesPerSecond)
        driver.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, hz), maximum: hz, preferred: hz)
        driver.add(to: .main, forMode: .common)
        link = driver
    }

    @objc func stopFollowing() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        deadline = 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Model frames arrive separately for the list and the input. Sample
        // them together on the display tick once both have been laid out.
        if link == nil || list?.bounds.width != bounds.width {
            apply(height: bounds.height)
        }
    }

    @objc private func displayFrame() {
        guard window != nil, CACurrentMediaTime() < deadline,
              let surface = composer?.surfaceView, surface.window === window else {
            stopFollowing()
            apply(height: bounds.height)
            return
        }
        // Unless SwiftUI has already supplied intermediate geometry, the
        // difference between the two trees is the remaining displacement.
        // Using the top of the input includes the changing glass margins.
        var height = bounds.height
        if let visible = surface.layer.presentation(), visible.superlayer != nil,
           let container = layer.presentation(), container.superlayer != nil,
           !visible.bounds.isEmpty {
            let displayedTop = visible.convert(visible.bounds, to: container).minY
            let finalTop = surface.convert(surface.bounds, to: self).minY
            let delta = displayedTop - finalTop
            if delta.isFinite, abs(delta) < (window?.bounds.height ?? 0) {
                height += delta
            }
        }
        apply(height: height)
    }

    private func apply(height: CGFloat) {
        guard !applying, let list, bounds.width > 0, height > 1 else { return }
        applying = true
        defer { applying = false }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let snapped = scale > 0 ? (height * scale).rounded() / scale : height
        let target = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: snapped)
        UIView.performWithoutAnimation {
            if list.frame != target { list.frame = target }
            let visible = snapped - list.adjustedContentInset.bottom
            guard abs(visible - lastHeight) > 0.01 else { return }
            let hadHeight = lastHeight > 0
            lastHeight = visible
            if hadHeight { didResize?() }
        }
    }
}
