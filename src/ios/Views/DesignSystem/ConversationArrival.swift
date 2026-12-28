import UIKit

/// Animate a real append at the newest edge, never a cell's appearance.
/// Capture only mounted rows. A streaming update with the same identity,
/// a reused cell and a page of history must not replay an arrival.
@MainActor
struct ConversationArrival<ID: Hashable> {
    typealias Row = (id: ID, view: UIView)
    static var animationKey: String { "psyche.incomingRow" }

    private let incoming: Set<ID>
    private var before: [ID: CGFloat] = [:]

    init?(incoming: Set<ID>, mounted: [Row], in list: UIScrollView) {
        guard !incoming.isEmpty, !mounted.isEmpty, list.window != nil,
              !UIAccessibility.isReduceMotionEnabled, !list.isTracking,
              !list.isDragging, !list.isDecelerating else { return nil }
        self.incoming = incoming
        for (id, view) in mounted {
            var y = view.convert(view.bounds, to: list).minY - list.bounds.minY
            // A second reply can arrive during the first one's spring. Only
            // include a presentation offset if we actually own a live track.
            if view.layer.animation(forKey: Self.animationKey) != nil,
               let drawn = view.layer.presentation() {
                y += drawn.position.y - view.layer.position.y
            }
            before[id] = y
        }
    }

    func animate(_ mounted: [Row], in list: UIScrollView) {
        guard let window = list.window, !list.isTracking, !list.isDragging,
              !list.isDecelerating, !UIAccessibility.isReduceMotionEnabled else { return }
        let band = list.bounds.inset(by: list.adjustedContentInset)
        guard band.height > 0 else { return }
        let frames = mounted.map { ($0.id, $0.view, $0.view.convert($0.view.bounds, to: list)) }
        let block = frames.reduce(CGRect.null) { result, row in
            incoming.contains(row.0) ? result.union(row.2) : result
        }
        guard !block.isNull, block.height > 0, block.intersects(band) else { return }

        let start = CACurrentMediaTime()
        let refresh = Float(window.screen.maximumFramesPerSecond)
        // Reserve one shared start time and displacement for all new rows.
        // Limit exceptionally long replies to one viewport of travel.
        let travel = min(block.height, band.height)
        for (id, view, frame) in frames {
            let delta: CGFloat
            if incoming.contains(id) {
                delta = travel
            } else if let prior = before[id] {
                delta = prior - (frame.minY - list.bounds.minY)
            } else {
                continue
            }
            guard delta.isFinite, abs(delta) > 0.5, frame.intersects(list.bounds) else { continue }
            let spring = CASpringAnimation(keyPath: "position.y")
            spring.mass = 1
            spring.stiffness = 400
            spring.damping = 40
            spring.isAdditive = true
            spring.fromValue = min(band.height, max(-band.height, delta))
            spring.toValue = 0
            spring.duration = spring.settlingDuration
            spring.speed = Float(spring.duration / 0.4)
            spring.beginTime = view.layer.convertTime(start, from: nil)
            spring.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refresh), maximum: refresh, preferred: refresh)
            view.layer.add(spring, forKey: Self.animationKey)
        }
    }
}
