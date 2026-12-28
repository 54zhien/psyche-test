import Foundation

struct RoomScrollPosition {
    private(set) var followsBottom = true

    mutating func userMoved(distanceFromBottom: CGFloat) {
        followsBottom = distanceFromBottom <= 18
    }

    mutating func showHistoryTarget() {
        followsBottom = false
    }

    func destination(height: CGFloat, content: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat? {
        followsBottom ? max(-top, content + bottom - height) : nil
    }
}

/// Nagram CoreList's smooth deceleration. Render at most one viewport of
/// travel, even if the target is thousands of rows from the current screen.
struct ConversationJumpMotion {
    static let naturalDuration: TimeInterval = 1.6
    static let angularFrequency = 2 * Double.pi / 0.6
    let duration: TimeInterval
    let travel: CGFloat
    private var progress: CGFloat = 0

    init(distance: CGFloat, viewport: CGFloat, reduceMotion: Bool) {
        travel = min(abs(distance), max(0, viewport))
        duration = reduceMotion || travel < 1 ? 0 : 1.15
    }

    var isFinished: Bool { progress >= 1 }

    /// Evaluate the same critically damped spring when a gesture takes over
    /// before Core Animation has installed a presentation layer.
    mutating func advance(from offset: CGFloat, to destination: CGFloat, elapsed: TimeInterval) -> CGFloat {
        guard duration > 0, elapsed < duration, !isFinished else {
            progress = 1
            return destination
        }
        let x = Self.angularFrequency * Self.naturalDuration * max(0, elapsed / duration)
        let next = max(progress, CGFloat(1 - (1 + x) * exp(-x)))
        let fraction = (next - progress) / (1 - progress)
        progress = next
        return offset + (destination - offset) * fraction
    }
}

enum ConversationChromeGeometry {
    /// The fade extends only this far past the measured header or composer.
    static let overlap: CGFloat = 12

    static func composerBlurExtra(composerInset: CGFloat) -> CGFloat {
        max(0, composerInset) + overlap
    }
}
