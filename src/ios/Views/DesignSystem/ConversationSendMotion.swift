import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One continuous progress value drives both axes and the destination reveal.
struct ConversationSendMotion {
    static let duration: TimeInterval = 0.30
    static let handoff: TimeInterval = 0.27
    static let targetWait: TimeInterval = 0.20

    /// Start only after the previews are laid out. A delayed first raster or
    /// a missed vsync must not consume the flight before the user sees it.
    struct FrameClock {
        private(set) var elapsed: TimeInterval = 0
        private var previous: TimeInterval?
        var started: Bool { previous != nil }

        mutating func start(at time: TimeInterval) { previous = time }

        mutating func sample(at time: TimeInterval) -> ConversationSendMotion {
            if let previous, time > previous {
                elapsed += min(time - previous, 1.0 / 30)
                self.previous = time
            }
            return ConversationSendMotion(elapsed: elapsed)
        }
    }

    private let horizontal: CGFloat
    let vertical: CGFloat
    let bubbleMix: CGFloat
    let reveal: CGFloat
    let finished: Bool

    init(elapsed: TimeInterval) {
        let t = min(1, max(0, elapsed / Self.duration))
        // The horizontal displacement leads the vertical one. Size follows
        // vertical travel so the caption and media edges never pass each other.
        horizontal = Self.bezier(t, x1: 0.23, y1: 1, x2: 0.32, y2: 1)
        vertical = Self.bezier(t, x1: 0.20, y1: 0.01, x2: 0.28, y2: 0.91)
        bubbleMix = min(1, max(0, elapsed / 0.09))
        reveal = min(1, max(0, (elapsed - Self.handoff) / (Self.duration - Self.handoff)))
        finished = elapsed >= Self.duration
    }

    private static func bezier(_ t: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> CGFloat {
        guard t > 0, t < 1 else { return CGFloat(t) }
        func point(_ p: Double, _ a: Double, _ b: Double) -> Double {
            let q = 1 - p
            return p * (3 * q * q * a + 3 * q * p * b + p * p)
        }
        var low = 0.0, high = 1.0
        for _ in 0..<14 {
            let p = (low + high) * 0.5
            if point(p, x1, x2) < t { low = p } else { high = p }
        }
        return CGFloat(point((low + high) * 0.5, y1, y2))
    }

    func frame(from source: CGRect, to target: CGRect) -> CGRect {
        if finished { return target }
        let width = source.width + (target.width - source.width) * vertical
        let height = source.height + (target.height - source.height) * vertical
        let centerX = source.midX + (target.midX - source.midX) * horizontal
        let centerY = source.midY + (target.midY - source.midY) * vertical
        return CGRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
    }

    /// Reveal the final layout from the last visible line up, without scaling
    /// its glyphs or rewrapping the caption while it moves.
    func textFrames(from source: CGRect, to bubble: CGRect, inset: CGSize) -> (draft: CGRect, bubble: CGRect) {
        let x = source.minX + (bubble.minX + inset.width - source.minX) * horizontal
        let y = source.maxY + (bubble.maxY - inset.height - source.maxY) * vertical
        let draft = CGRect(x: x, y: y - source.height, width: source.width, height: source.height)
        let startWidth = source.width + inset.width * 2
        let startHeight = source.height + inset.height * 2
        let width = startWidth + (bubble.width - startWidth) * horizontal
        let height = startHeight + (bubble.height - startHeight) * vertical
        return (draft, CGRect(x: x - inset.width, y: y + inset.height - height, width: width, height: height))
    }
}

#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI
import UIKit

struct SendingThumbnail {
    let image: UIImage?
    let update: @MainActor (UIImage) -> Void
}

private struct SendingThumbnailKey: EnvironmentKey {
    static let defaultValue: SendingThumbnail? = nil
}

extension EnvironmentValues {
    var sendingThumbnail: SendingThumbnail? {
        get { self[SendingThumbnailKey.self] }
        set { self[SendingThumbnailKey.self] = newValue }
    }
}

/// The small composer frame remains visible while the full tile decodes.
@MainActor
private final class FlyingTile: UIView {
    let photo = UIImageView()
    let startRadius: CGFloat
    var endRadius: CGFloat = 8
    private let badge: UIImageView?
    private let placeholder = UILabel()

    init(image: UIImage?, name: String, video: Bool, radius: CGFloat) {
        startRadius = radius
        badge = video ? UIImageView(image: PsycheIcon.uiImage(for: "play.fill", pointSize: 11)
            ?? UIImage(systemName: "play.fill")) : nil
        super.init(frame: .zero)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = radius
        backgroundColor = .secondarySystemBackground
        photo.contentMode = .scaleAspectFill
        photo.image = image
        addSubview(photo)
        placeholder.text = name
        placeholder.numberOfLines = 2
        placeholder.textAlignment = .center
        placeholder.font = .preferredFont(forTextStyle: .caption2)
        placeholder.lineBreakMode = .byTruncatingMiddle
        placeholder.isHidden = image != nil
        addSubview(placeholder)
        if let badge {
            badge.image = badge.image?.withRenderingMode(.alwaysTemplate)
            badge.tintColor = .white
            badge.contentMode = .center
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            badge.layer.cornerRadius = 10
            badge.clipsToBounds = true
            addSubview(badge)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        photo.frame = bounds
        placeholder.frame = bounds.insetBy(dx: 5, dy: 0)
        badge?.frame = CGRect(x: 5, y: bounds.height - 25, width: 20, height: 20)
    }

    func replace(with image: UIImage) {
        guard photo.image !== image else { return }
        if window != nil, photo.image != nil {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.08
            photo.layer.add(fade, forKey: "higherResolution")
        }
        photo.image = image
        placeholder.isHidden = true
    }
}

@MainActor
private final class FlyingBubble: UIView {
    let text: UIImageView
    let singleLine: Bool
    private let shape: ChatBubbleShape
    private let clip = CAShapeLayer()

    init(image: UIImage, size: CGSize, singleLine: Bool, neighbors: BubbleNeighbors, traits: UITraitCollection) {
        text = UIImageView(image: image)
        self.singleLine = singleLine
        shape = ChatBubbleShape(side: .outgoing, neighbors: neighbors)
        super.init(frame: .zero)
        text.frame = CGRect(origin: .zero, size: size)
        backgroundColor = UserBubbleSurface.fillColor.resolvedColor(with: traits)
        layer.mask = clip
        addSubview(text)
        accessibilityIdentifier = "chat.send.bubblePreview"
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = bounds
        clip.path = shape.path(in: bounds).cgPath
        CATransaction.commit()
        text.frame.origin = CGPoint(x: 0, y: bounds.height - text.bounds.height)
    }
}

/// Capture already-decoded composer content in its own window.
@MainActor
final class ComposerSendSource {
    fileprivate weak var field: UIView?
    fileprivate let tiles = NSMapTable<NSUUID, ComposerSendOrigin.Anchor>.strongToWeakObjects()
    private(set) var generation = 0

    /// The text view supplies its own rendered text, including line breaks,
    /// mentions, the current scroll position and the configured font.
    func attach(_ textView: UITextView) { field = textView }

    func capture(text: String, files: [UUID]) -> ConversationSendFlight? {
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        let anchors = files.map { tiles.object(forKey: $0 as NSUUID) }
        guard let window = field?.window ?? anchors.compactMap({ $0?.window }).first else { return nil }
        let flight = ConversationSendFlight(source: self, generation: generation, window: window)
        if let field = field as? UITextView, field.window === window, !text.isEmpty {
            flight.addText(text, field: field, window: window)
        }
        for (index, anchor) in anchors.enumerated() {
            guard let anchor, anchor.window === window else { continue }
            flight.addFile(index, anchor: anchor, window: window)
        }
        return flight
    }

    func cancel() {
        generation &+= 1
        ConversationSendFlight.cancel(from: self)
    }

    fileprivate func isCurrent(_ value: Int) -> Bool { generation == value }
}

struct ComposerSendOrigin: UIViewRepresentable {
    let source: ComposerSendSource
    var file: UUID?
    var preview: UIImage?
    var name = ""
    var isVideo = false
    var cornerRadius: CGFloat = 0

    final class Anchor: UIView {
        var preview: UIImage?
        var name = ""
        var isVideo = false
        var cornerRadius: CGFloat = 0
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        if let file {
            view.preview = preview
            view.name = name
            view.isVideo = isVideo
            view.cornerRadius = cornerRadius
            source.tiles.setObject(view, forKey: file as NSUUID)
        } else {
            source.field = view
        }
    }
}

/// A table/collection cell clips its children, and may be remounted as local
/// attachment metadata arrives. Animate lightweight, non-interactive previews
/// in the originating window, following the actual row through those changes.
@MainActor
final class ConversationSendFlight: NSObject, ObservableObject {
    enum Part: Hashable { case text, file(Int) }

    @MainActor private final class Preview {
        let start: CGRect
        let view: UIView
        weak var target: UIView?
        var lastFrame: CGRect?
        var bubble: FlyingBubble?
        var neighbors = BubbleNeighbors()
        var singleLine = false
        var render: (@MainActor (CGSize) -> UIImage?)?
        var attemptedRender = false

        func remove() {
            view.removeFromSuperview()
            bubble?.removeFromSuperview()
        }

        func mountBubble(in window: UIWindow, size: CGSize) {
            guard !attemptedRender, let render else { return }
            attemptedRender = true
            self.render = nil
            // Do not rasterize a whole document for a single send.
            guard size.width <= window.bounds.width, size.height <= window.bounds.height,
                  size.width * size.height <= 160_000, let image = render(size) else { return }
            let traits = target?.traitCollection ?? window.traitCollection
            let lineHeight = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
            let contentHeight = size.height - UserMessageBubbleMetrics.verticalPadding * 2
            bubble = FlyingBubble(image: image, size: size, singleLine: singleLine && contentHeight <= lineHeight * 1.35,
                                  neighbors: neighbors, traits: traits)
        }

        init(_ view: UIView, at frame: CGRect) {
            self.start = frame
            self.view = view
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.isAccessibilityElement = false
        }
    }

    private static var pending: [String: ConversationSendFlight] = [:]
    private weak var source: ComposerSendSource?
    private let generation: Int
    private weak var window: UIWindow?
    private var previews: [Part: Preview] = [:]
    private var messageID: String?
    private var link: CADisplayLink?
    private var clock = ConversationSendMotion.FrameClock()
    private var deadline: CFTimeInterval = 0
    private var siblingDeadline: CFTimeInterval?
    @Published fileprivate private(set) var revealed: Set<Part> = []

    fileprivate init(source: ComposerSendSource, generation: Int, window: UIWindow) {
        self.source = source
        self.generation = generation
        self.window = window
        super.init()
    }

    fileprivate func addText(_ text: String, field: UITextView, window: UIWindow) {
        guard !field.bounds.isEmpty, field.textStorage.length > 0 else { return }
        // Both composers use TextKit 1. Draw only the visible glyphs so an
        // expanded editor, caret, selection or old scroll offset can't fly out.
        let layout = field.layoutManager
        let container = field.textContainer
        let inset = field.textContainerInset
        let viewport = field.bounds.offsetBy(dx: -inset.left, dy: -inset.top)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        guard glyphs.length > 0 else { return }
        let used = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let visible = used.integral.intersection(viewport)
        guard !visible.isEmpty, visible.width <= window.bounds.width, visible.height <= window.bounds.height else { return }
        let fieldFrame = Self.renderedFrame(field, in: window)
        let frame = visible.offsetBy(dx: fieldFrame.minX - viewport.minX, dy: fieldFrame.minY - viewport.minY)
        guard window.bounds.intersects(frame) else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let image = UIGraphicsImageRenderer(size: visible.size, format: format).image { _ in
            let origin = CGPoint(x: -visible.minX, y: -visible.minY)
            layout.drawBackground(forGlyphRange: glyphs, at: origin)
            layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }
        let view = UIImageView(image: image)
        view.accessibilityIdentifier = "chat.send.textPreview"
        let preview = Preview(view, at: frame)
        let lineHeight = field.font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
        preview.singleLine = !text.contains("\n") && used.height <= lineHeight * 1.35
        previews[.text] = preview
    }

    fileprivate func addFile(_ index: Int, anchor: ComposerSendOrigin.Anchor, window: UIWindow) {
        let frame = Self.renderedFrame(anchor, in: window)
        guard !frame.isEmpty, window.bounds.intersects(frame) else { return }
        let tile = FlyingTile(image: anchor.preview, name: anchor.name, video: anchor.isVideo, radius: anchor.cornerRadius)
        previews[.file(index)] = Preview(tile, at: frame)
    }

    fileprivate func thumbnail(for part: Part) -> SendingThumbnail? {
        guard let tile = previews[part]?.view as? FlyingTile else { return nil }
        return SendingThumbnail(image: tile.photo.image) { [weak tile] in tile?.replace(with: $0) }
    }

    /// Register only a particular new local message. History, reloaded rows
    /// and simultaneous identical sends cannot consume each other's animation.
    func register(messageID: String) {
        guard !previews.isEmpty, source?.isCurrent(generation) == true, let window else { return }
        // Bridge the same transaction that clears the composer. Waiting for
        // the first display-link callback here leaves an empty frame.
        for preview in previews.values {
            preview.view.frame = preview.start
            window.addSubview(preview.view)
        }
        self.messageID = messageID
        Self.pending[messageID] = self
        deadline = CACurrentMediaTime() + ConversationSendMotion.targetWait
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        let refresh = Float(window.screen.maximumFramesPerSecond)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refresh), maximum: refresh, preferred: refresh)
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    fileprivate static func lookup(id: String, part: Part) -> ConversationSendFlight? {
        guard let flight = pending[id], flight.previews[part] != nil else { return nil }
        return flight
    }

    fileprivate static func cancel(from source: ComposerSendSource) {
        for flight in Array(pending.values) where flight.source === source { flight.finish() }
    }

    fileprivate func connect(_ view: UIView, part: Part, neighbors: BubbleNeighbors, cornerRadius: CGFloat,
                             render: @escaping @MainActor (CGSize) -> UIImage?) {
        guard let preview = previews[part] else { return }
        // A detached sizing host may lay out the same message after its live cell.
        if let window, preview.target?.window === window, view.window !== window { return }
        preview.target = view
        preview.neighbors = neighbors
        if let tile = preview.view as? FlyingTile { tile.endRadius = cornerRadius }
        if part == .text, !preview.attemptedRender { preview.render = render }
    }

    /// During an animated keyboard or list inset update, UIView.convert reports
    /// the final model geometry. Sample both ends in the same presentation tree.
    private static func renderedFrame(_ view: UIView, in window: UIWindow) -> CGRect {
        if let layer = view.layer.presentation(), layer.superlayer != nil,
           let root = window.layer.presentation(), !layer.bounds.isEmpty {
            let frame = layer.convert(layer.bounds, to: root)
            if !frame.isNull, !frame.isInfinite, !frame.isEmpty { return frame }
        }
        return view.convert(view.bounds, to: window)
    }

    func finish() {
        link?.invalidate()
        link = nil
        if let messageID, Self.pending[messageID] === self {
            Self.pending.removeValue(forKey: messageID)
        }
        reveal(Set(previews.keys))
        for preview in previews.values { preview.remove() }
        previews.removeAll()
    }

    private func reveal(_ parts: Set<Part>) {
        guard !parts.isSubset(of: revealed) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { revealed.formUnion(parts) }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window, window.windowScene?.activationState == .foregroundActive,
              source?.isCurrent(generation) == true, !UIAccessibility.isReduceMotionEnabled else {
            finish()
            return
        }
        let now = CACurrentMediaTime()
        if clock.started && now >= deadline { finish(); return }
        // Collect all geometry first. A caption and its tiles can be mounted in
        // different layout passes. They still depart on the same display frame.
        for preview in previews.values {
            if let target = preview.target, target.window === window, !target.bounds.isEmpty {
                let frame = Self.renderedFrame(target, in: window)
                if !frame.isEmpty, clock.started || window.bounds.intersects(frame) {
                    preview.lastFrame = frame
                }
            }
        }
        if !clock.started {
            let ready = previews.filter { $0.value.lastFrame != nil }
            if ready.isEmpty {
                if now >= deadline { finish() }
                return
            }
            // Give sibling views two frames to join, without stalling a visible
            // tile when the rest of a big grid is collapsed or off screen.
            if ready.count < previews.count, now < deadline {
                if siblingDeadline == nil {
                    siblingDeadline = now + 2 / Double(max(60, window.screen.maximumFramesPerSecond))
                }
                if now < (siblingDeadline ?? now) { return }
            }
            var omitted = Set(previews.keys).subtracting(ready.keys)
            if let preview = ready[.text], let target = preview.target {
                preview.mountBubble(in: window, size: target.bounds.size)
                if preview.bubble == nil { omitted.insert(.text) }
            }
            // An oversized text message falls back independently. Its photo or
            // movie can still use the regular transition.
            for part in omitted { previews.removeValue(forKey: part)?.remove() }
            reveal(omitted)
            guard !previews.isEmpty else { finish(); return }
            let start = CACurrentMediaTime()
            clock.start(at: start)
            deadline = start + 1.5
        }

        let motion = clock.sample(at: link.timestamp)
        if motion.finished { finish(); return }
        let opacity = 1 - motion.reveal
        for (part, preview) in previews {
            // Keep the last good geometry while a backing row is remounted.
            guard let rect = preview.lastFrame else { continue }
            let view = preview.view
            if part == .text, let bubble = preview.bubble {
                if bubble.superview == nil { window.insertSubview(bubble, belowSubview: view) }
                let padding = CGSize(width: UserMessageBubbleMetrics.horizontalPadding,
                                     height: UserMessageBubbleMetrics.verticalPadding)
                let frames = motion.textFrames(from: preview.start, to: rect, inset: padding)
                view.frame = frames.draft
                bubble.frame = frames.bubble
                let mix = bubble.singleLine ? motion.bubbleMix : 1
                bubble.alpha = opacity * mix
                view.alpha = opacity * (1 - mix)
            } else if let tile = view as? FlyingTile {
                tile.frame = motion.frame(from: preview.start, to: rect)
                tile.layer.cornerRadius = tile.startRadius + (tile.endRadius - tile.startRadius) * motion.vertical
                tile.alpha = opacity
            }
        }
        // Put the live content under the opaque preview before fading the
        // preview away, avoiding a translucent flash during the handoff.
        if clock.elapsed >= ConversationSendMotion.handoff { reveal(Set(previews.keys)) }
    }
}

private struct SendDestinationAnchor: UIViewRepresentable {
    let flight: ConversationSendFlight
    let part: ConversationSendFlight.Part
    let neighbors: BubbleNeighbors
    let cornerRadius: CGFloat
    let renderer: (@MainActor (CGSize, EnvironmentValues) -> UIImage?)?

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let environment = context.environment
        flight.connect(view, part: part, neighbors: neighbors, cornerRadius: cornerRadius) { size in
            renderer?(size, environment)
        }
    }
}

private struct SendingContent: ViewModifier {
    @ObservedObject var flight: ConversationSendFlight
    let part: ConversationSendFlight.Part
    var neighbors = BubbleNeighbors()
    var cornerRadius: CGFloat = 8
    var renderer: (@MainActor (CGSize, EnvironmentValues) -> UIImage?)? = nil

    func body(content: Content) -> some View {
        content
            .environment(\.sendingThumbnail, flight.thumbnail(for: part))
            .opacity(flight.revealed.contains(part) ? 1 : 0)
            .background {
                SendDestinationAnchor(flight: flight, part: part, neighbors: neighbors,
                                      cornerRadius: cornerRadius, renderer: renderer)
            }
    }
}

extension View {
    @MainActor @ViewBuilder
    func outgoingSendBubble(_ messageID: String, neighbors: BubbleNeighbors) -> some View {
        let live = modifier(UserBubbleSurface(neighbors: neighbors))
        if let flight = ConversationSendFlight.lookup(id: messageID, part: .text) {
            live.modifier(SendingContent(flight: flight, part: .text, neighbors: neighbors) { size, environment in
                // Render only the actual padded text. The outgoing contour can
                // then expand independently without distorting a single glyph.
                let renderer = ImageRenderer(content: self
                    .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                    .environment(\.colorScheme, environment.colorScheme)
                    .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
                    .environment(\.layoutDirection, environment.layoutDirection)
                    .environment(\.displayScale, environment.displayScale))
                renderer.proposedSize = ProposedViewSize(size)
                renderer.scale = environment.displayScale
                return renderer.uiImage
            })
        } else {
            live
        }
    }

    @MainActor @ViewBuilder
    func sendDestination(_ messageID: String?, part: ConversationSendFlight.Part, cornerRadius: CGFloat = 8) -> some View {
        if let messageID, let flight = ConversationSendFlight.lookup(id: messageID, part: part) {
            modifier(SendingContent(flight: flight, part: part, cornerRadius: cornerRadius))
        } else {
            self
        }
    }
}
#endif
