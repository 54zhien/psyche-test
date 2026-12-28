import Foundation

/// Movement is in points, but the eye also follows the time it takes a spark
/// to cross the exposed rail. Both rates must increase when the rail grows.
struct ThinkingFlow {
    static let transition: Double = 0.12

    static func speed(rank: Double, visibleWidth: Double) -> Double {
        let r = min(1, max(0, rank))
        // Keep Low unchanged and soften the acceleration into the last stop.
        return max(1, visibleWidth) * (0.34 + 0.45 * r + 0.14 * r * r * r * r)
    }

    // Keep depth variation narrow enough that even the slowest new sparks
    // beat the fastest at the previous stop on a six-tier control.
    static func multiplier(index: Int) -> Double {
        0.96 + 0.08 * (Double((index * 37) % 101) / 100)
    }

    private let start: Double
    private let origin: Double
    private let initial: Double
    let target: Double

    init(now: Double, speed: Double, previous: ThinkingFlow? = nil) {
        let sample = previous?.sample(at: now)
        start = now
        origin = sample?.distance ?? 0
        initial = sample?.speed ?? speed
        target = speed
    }

    func sample(at time: Double) -> (speed: Double, distance: Double) {
        let t = max(0, time - start)
        // Cubic ease-out and its integral. A smoothstep restarts with zero
        // slope on every touch sample and barely accelerates on a 120 Hz drag.
        // Retarget from the instantaneous velocity and keep the phase intact.
        let delta = target - initial
        if t >= Self.transition {
            let tween = Self.transition * (initial + 0.75 * delta)
            return (target, origin + tween + target * (t - Self.transition))
        }
        let u = t / Self.transition
        let v = initial + delta * u * (3 - u * (3 - u))
        let tween = Self.transition * u * (initial + delta * u * (1.5 - u * (1 - 0.25 * u)))
        return (v, origin + tween)
    }
}
