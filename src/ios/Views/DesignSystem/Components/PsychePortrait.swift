import SwiftUI
import UIKit

/// Store-independent renderer for a resolved Olympus identity. A conversation
/// that already owns a live BloubAvatar can pass it directly to the row instead.
struct PsychePortrait: View {
    let shape: BotAvatarShape
    let size: CGFloat
    var activity: BloubActivity = .idle
    var hex: String? = nil
    var animated = false
    var cutoutWidth: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @Environment(\.psycheReduceMotion) private var reduceMotion

    var body: some View {
        let face = shape.olympusShape ?? shape
        let color = hex ?? face.avatarHex
        let side = size * 1.34
        let dark = scheme == .dark
        let style = BloubStyle(
            shape: face, expression: .curious, ink: BloubStyle.color(color),
            paper: BloubStyle.paper(for: color, dark: dark, shape: face),
            size: side, scale: scale, border: .black, width: cutoutWidth,
            lightParticles: dark && BloubStyle.isBlack(color),
            contrastEdge: cutoutWidth == 0 && BloubStyle.needsContrastEdge(color, dark: dark)
        )
        Group {
            if let clip = OlympusMotion(style, activity) {
                if animated && !reduceMotion && phase == .active {
                    PsycheMovingPortrait(motion: clip, activity: activity)
                        .id(face.rawValue + "/" + activity.rawValue)
                } else {
                    PsychePortraitFrame(motion: clip, elapsed: nil)
                }
            } else {
                PsycheIconView(.bot, size: size * 0.75)
                    .foregroundStyle(Color(uiColor: style.ink))
            }
        }
        .frame(width: side, height: side)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: face.avatarTitle))
    }
}

private struct PsycheMovingPortrait: View {
    let motion: OlympusMotion
    let activity: BloubActivity
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { clock in
            let elapsed = max(0, clock.date.timeIntervalSince(start))
            let once = activity == .wink || activity == .burst
            PsychePortraitFrame(motion: motion, elapsed: once ? elapsed.truncatingRemainder(dividingBy: activity.duration + 0.6) : elapsed)
        }
    }
}

private struct PsychePortraitFrame: View {
    let motion: OlympusMotion
    let elapsed: Double?
    var body: some View {
        Canvas { context, _ in
            context.withCGContext { cg in
                cg.saveGState()
                motion.draw(in: cg, elapsed: elapsed)
                cg.restoreGState()
            }
        }
    }
}

/// Overlapping home portraits use the actual foreground silhouette as an
/// alpha knockout. The surrounding content remains visible through each gap.
struct PsychePortraitGroup: View {
    let faces: [BotAvatarShape]
    let size: CGFloat

    var body: some View {
        let count = faces.count
        let side = size * (count <= 1 ? 1 : count == 2 ? 0.66 : 0.55)
        let offset = size * 0.20
        ZStack {
            if faces.isEmpty { PsycheIconView(.group, size: size * 0.55) }
            ForEach(0..<min(3, count), id: \.self) { index in
                let x: CGFloat = count == 1 || (count == 3 && index == 2) ? 0 : (index == 1 ? offset : -offset)
                let y: CGFloat = count == 1 ? 0 : (index == 0 || (index == 1 && count > 2) ? -offset : offset)
                if index > 0 {
                    PsychePortrait(shape: faces[index], size: side, cutoutWidth: HomeDockMetrics.avatarRingWidth(for: side))
                        .offset(x: x, y: y)
                        .blendMode(.destinationOut)
                }
                PsychePortrait(shape: faces[index], size: side).offset(x: x, y: y)
            }
            if count > 3 {
                let badge = Text(verbatim: "+\(count - 3)")
                    .font(.system(size: size * 0.26, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: side, height: side)
                badge.background(Capsule().fill(.black)).offset(x: offset, y: offset).blendMode(.destinationOut)
                badge.foregroundStyle(PsycheColors.textPrimary).offset(x: offset, y: offset)
            }
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(faces.isEmpty ? Text("Group chat") : Text("\(count) members"))
    }
}
