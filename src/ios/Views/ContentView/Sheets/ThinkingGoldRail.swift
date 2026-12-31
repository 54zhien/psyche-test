import SwiftUI
import QuartzCore

/// Stable seeds keep the same stone edges and particles across redraws.
func thinkingNoise(_ seed: Double) -> CGFloat {
    let n = sin(seed * 13.47 + 0.4) * 32741.17
    return CGFloat(n - floor(n))
}

/// One display clock drives the thumb, stops and stream. The outer page
/// transition can't interpolate the local rank, even on first insertion.
struct ThinkingGoldRail: View {
    private let track: BotThinkingControl.Track
    private let paused: Bool
    private let request: Request
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var scheme
    @State private var motion: Motion
    @State private var playback: Playback

    init(track: BotThinkingControl.Track, paused: Bool, rank: CGFloat, stop: Int?, pressed: Bool) {
        self.track = track
        self.paused = paused
        let span = max(track.leftEdge(at: rank) + track.radius, min(68, track.width))
        let speed = ThinkingFlow.speed(rank: Double(rank), visibleWidth: Double(span))
        let next = Request(rank: rank, stop: stop ?? 0, speed: speed, tracking: pressed)
        request = next
        let clock = Playback(held: paused)
        _playback = State(initialValue: clock)
        _motion = State(initialValue: Motion(next, at: clock.time))
    }

    var body: some View {
        let still = paused || reduceMotion || scenePhase != .active
        let mirrored = layoutDirection == .rightToLeft
        let width = track.width
        let radius = track.radius
        let strongest = request.stop == track.count - 1
        TimelineView(.animation(minimumInterval: 1.0 / 120, paused: still)) { _ in
            let frame = reduceMotion
                ? Pose(edge: request.rank, intensity: request.rank)
                : motion.frame(at: playback.time)
            let edge = request.tracking ? request.rank : frame.edge
            let filled = track.leftEdge(at: edge)
            ZStack(alignment: .leading) {
                ThinkingGoldStream(width: filled, track: track, rank: edge, distance: frame.distance,
                                   outflowPhase: frame.outflowPhase, withdrawal: frame.withdrawal, mirrored: mirrored)
                    .frame(width: width, height: PsycheControlHeight.standard)
                ThinkingGoldStone(rank: frame.intensity, light: strongest ? 1 : frame.light,
                                  pressed: request.tracking, dark: scheme == .dark, steady: strongest)
                    .equatable()
                    .frame(width: 2 * radius, height: 2 * radius)
                    .offset(x: filled)
            }
            .frame(width: width, height: PsycheControlHeight.standard, alignment: .leading)
            .environment(\.layoutDirection, .leftToRight)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .transaction { $0.animation = nil }
        }
        .onChange(of: request) { next in
            motion = Motion(next, at: playback.time, previous: reduceMotion ? nil : motion)
        }
        .onChange(of: still) { playback.hold($0) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // The slide only translates the finished frame. On a cancelled swipe
    // the pulse, particles and any in-flight thumb move continue together.
    private struct Playback {
        private var heldAt: Double?
        private var elapsedPause: Double = 0

        init(held: Bool) {
            heldAt = held ? CACurrentMediaTime() : nil
        }

        var time: Double { (heldAt ?? CACurrentMediaTime()) - elapsedPause }

        mutating func hold(_ value: Bool) {
            if value {
                if heldAt == nil { heldAt = CACurrentMediaTime() }
            } else if let heldAt {
                elapsedPause += CACurrentMediaTime() - heldAt
                self.heldAt = nil
            }
        }
    }

    private struct Pose {
        let edge: CGFloat
        let intensity: CGFloat
        var distance: CGFloat = 0
        var outflowPhase: CGFloat = 0
        var light: CGFloat = 0.55
        var withdrawal: CGFloat?
    }

    private struct Request: Equatable {
        let rank: CGFloat
        let stop: Int
        let speed: Double
        let tracking: Bool
    }

    private struct Motion {
        let request: Request
        let flow: ThinkingFlow
        let outflow: ThinkingFlow
        let pulse: ThinkingFlow
        let start: Double
        let origin: CGFloat
        let intensityOrigin: CGFloat
        let duration: Double
        let released: Bool
        let crossing: (time: Double, retreat: Bool)?

        init(_ next: Request, at time: Double, previous: Motion? = nil) {
            let current = previous?.frame(at: time)
            request = next
            flow = ThinkingFlow(now: time, speed: next.speed, previous: previous?.flow)
            // The dust follows the same pause/retarget clock, but its lifetime
            // is independent of the length of the incoming stream.
            outflow = ThinkingFlow(now: time, speed: 0.44 + 0.5 * Double(next.rank),
                                   previous: previous?.outflow)
            pulse = ThinkingFlow(now: time, speed: 0.35 + 1.35 * Double(next.rank * next.rank),
                                 previous: previous?.pulse)
            start = time
            origin = current?.edge ?? next.rank
            intensityOrigin = current?.intensity ?? next.rank
            released = previous?.request.tracking == true
            // Repeated taps continue from the presentation position. A finger
            // release has only a short, critically damped detent snap left.
            duration = released ? 0.16 : 0.27 + 0.14 * Double(abs(next.rank - origin))
            if let old = previous?.request.stop, old != next.stop {
                crossing = (time, next.stop < old)
            } else {
                crossing = previous?.crossing
            }
        }

        func frame(at now: Double) -> Pose {
            let elapsed = max(0, now - start)
            let u = min(1, CGFloat(elapsed / duration))
            let tail = (1 - u) * (1 - u) * (1 - u)
            let ease = released ? tail : tail * (1 + 3 * u)
            let edge = request.tracking ? request.rank : request.rank + (origin - request.rank) * ease
            let t = min(1, CGFloat(elapsed / (request.tracking ? 0.085 : duration)))
            let intensity = request.rank + (intensityOrigin - request.rank) * (1 - t) * (1 - t)
            let breath = 0.5 - 0.5 * cos(2 * Double.pi * pulse.sample(at: now).distance)
            var light = CGFloat(breath)
            var withdrawal: CGFloat?
            if let crossing {
                let phase = CGFloat((now - crossing.time) / 0.44)
                if phase >= 0 && phase < 1 {
                    if crossing.retreat { withdrawal = phase }
                    else { light = max(light, sin(.pi * phase)) }
                }
            }
            return Pose(edge: min(1, max(0, edge)), intensity: min(1, max(0, intensity)),
                        distance: CGFloat(flow.sample(at: now).distance),
                        outflowPhase: CGFloat(outflow.sample(at: now).distance),
                        light: light, withdrawal: withdrawal)
        }
    }
}
