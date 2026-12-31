import SwiftUI
import UIKit

/// Color and motion express a stop's rank in this model. The selected
/// ThinkingLevel itself always comes from the model's original list.
enum EffortHue: UInt32 {
    case blue = 0x003CFF
    case purple = 0x8900FF
    case yellow = 0xFFEA00
    case orange = 0xFF8000
    case vermilion = 0xFF4000
    case red = 0xFF0000

    private static let standard: [Self] = [.blue, .purple, .yellow, .orange, .red]
    private static let extended: [Self] = [.blue, .purple, .yellow, .orange, .vermilion, .red]

    static func at(_ position: CGFloat, of count: Int) -> Self {
        guard count > 1 else { return .purple }
        let palette = count > 5 ? extended : standard
        let rank = min(1, max(0, position / CGFloat(count - 1)))
        return palette[Int((rank * CGFloat(palette.count - 1)).rounded())]
    }

    private var darkValue: UInt32 {
        switch self {
        case .blue: return 0x397AFF
        case .purple: return 0xAF48FF
        case .red: return 0xFF2424
        default: return rawValue
        }
    }

    var color: Color {
        Color(uiColor: PsycheUIColors.dynamic(light: rawValue, dark: darkValue))
    }

    private var lightInk: UInt32 {
        switch self {
        case .yellow: return 0xA87800
        case .orange: return 0xD95A00
        default: return rawValue
        }
    }

    // Mix opaque ink directly across each palette boundary. Retargeting an
    // inherited foreground style must never fade out the whole glyph layer.
    static func ink(rank: CGFloat, count: Int, dark: Bool) -> Color {
        let palette = count > 5 ? extended : standard
        let position = min(1, max(0, rank)) * CGFloat(palette.count - 1)
        let i = min(Int(position), palette.count - 2)
        let a = dark ? palette[i].darkValue : palette[i].lightInk
        let b = dark ? palette[i + 1].darkValue : palette[i + 1].lightInk
        let t = min(1, max(0, (Double(position) - Double(i) - 0.35) / 0.30))
        let mix = t * t * (3 - 2 * t)
        func component(_ shift: Int) -> Double {
            let start = Double((a >> shift) & 255)
            return (start + (Double((b >> shift) & 255) - start) * mix) / 255
        }
        return Color(red: component(16), green: component(8), blue: component(0))
    }
}

private let thinkingThumbRadius = PsycheRadius.surface

/// Settings edit the Bot default. In a conversation only the rail and its
/// detent labels edit the session, with no second menu or confirmation step.
struct BotThinkingControl: View {
    static let headerHeight = PsycheControlHeight.standard
    private static let labelHeight = PsycheControlHeight.compact
    static let panelHeight = headerHeight + PsycheControlHeight.standard + labelHeight
    let levels: [ThinkingLevel]
    @Binding var selection: ThinkingLevel?
    let returnToEditor: (() -> Void)?
    let paused: Bool

    init(levels: [ThinkingLevel], selection: Binding<ThinkingLevel?>,
         returnToEditor: (() -> Void)? = nil, paused: Bool = false) {
        self.paused = paused
        self.returnToEditor = returnToEditor
        self.levels = levels.filter(\.isEnabled)
        _selection = selection
    }

    private var selected: ThinkingLevel? {
        guard let selection, levels.contains(selection) else { return nil }
        return selection
    }

    private var settingsMenu: some View {
        Menu {
            Button("Default") { select(nil) }
            Divider()
            ForEach(levels, id: \.self) { level in
                Button { select(level) } label: { Text(verbatim: level.displayName) }
            }
        } label: {
            HStack(spacing: PsycheSpacing.xsPlus) {
                let hue = selected.flatMap { levels.firstIndex(of: $0) }.map {
                    EffortHue.at(CGFloat($0), of: levels.count)
                }
                Circle().fill(hue?.color ?? PsycheColors.textTertiary)
                    .frame(width: 7, height: 7)
                Text(verbatim: selected?.displayName ?? AppLocalized("Default"))
                    .contentTransition(.opacity)
                PsycheIconView(.chevronUpDown, size: PsycheIconMetrics.compact)
            }
            .foregroundStyle(PsycheColors.textSecondary)
            .frame(minHeight: Self.headerHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Thinking Level"))
        .accessibilityValue(Text(verbatim: selected?.displayName ?? AppLocalized("Default")))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PsycheSpacing.sm) {
                if let returnToEditor {
                    Button(action: returnToEditor) {
                        HStack(spacing: PsycheSpacing.xsPlus) {
                            PsycheIconView(systemName: "chevron.left", size: PsycheIconMetrics.compact)
                            Text("Thinking Level")
                        }
                        .frame(height: Self.headerHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Back"))
                    Spacer(minLength: 0)
                } else {
                    Text("Thinking Level")
                    Spacer(minLength: 0)
                    settingsMenu
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            if returnToEditor != nil, !levels.isEmpty {
                GeometryReader { proxy in
                    let track = Track(width: proxy.size.width, count: levels.count)
                    VStack(spacing: 0) {
                        InteractiveRail(track: track, levels: levels, selection: $selection, select: select, paused: paused)
                            .id(levels)
                        labels(track)
                    }
                }
                .frame(height: Self.panelHeight - Self.headerHeight)
                .task(id: paused) {
                    if !paused { PsycheHaptics.preparePatterns() }
                }
            }
        }
    }

    // The labels, tap boundaries, detents and both particle fields share the
    // same endpoints. Preserve room for a short stream even on narrow phones.
    struct Track {
        let width: CGFloat
        let count: Int
        let radius = thinkingThumbRadius
        var margin: CGFloat {
            let available = max(0, width - 2 * radius)
            guard count > 1 else { return available / 2 }
            let spare = (available - CGFloat(count - 1) * PsycheControlHeight.standard) / 2
            return min(PsycheControlHeight.standard, available * 0.145, max(min(27, available * 0.105), spare))
        }
        var travel: CGFloat { max(0, width - 2 * (radius + margin)) }
        var step: CGFloat { count > 1 ? travel / CGFloat(count - 1) : 0 }
        func center(_ index: CGFloat) -> CGFloat {
            count == 1 ? width / 2 : radius + margin + index * step
        }
        func leftEdge(at rank: CGFloat) -> CGFloat {
            margin + travel * min(1, max(0, rank))
        }
        func position(_ x: CGFloat) -> CGFloat {
            guard step > 0 else { return 0 }
            return min(CGFloat(count - 1), max(0, (x - center(0)) / step))
        }
    }

    /// Keep finger position, visible travel and the selected stop separate.
    /// Distances are capped in points so a two-stop rail never feels sticky.
    private struct DetentDrag {
        private let grabOffset: CGFloat
        private var lastX: CGFloat
        private var lastTime: Date
        private var lastImpactStop: Int?
        private var speed: CGFloat = 0
        private(set) var stop: Int
        private(set) var position: CGFloat

        init(start: CGFloat, time: Date, selected: Int?, track: Track) {
            let delta = start - track.center(CGFloat(selected ?? 0))
            let grabbed = abs(delta) <= min(track.radius + 4, track.step * 0.45)
            grabOffset = grabbed ? delta : 0
            lastX = start
            lastTime = time
            lastImpactStop = selected
            stop = Int(track.position(start - grabOffset).rounded())
            position = CGFloat(stop)
        }

        mutating func move(to x: CGFloat, time: Date, track: Track) {
            guard track.step > 0, track.count > 1 else { return }
            let dt = CGFloat(time.timeIntervalSince(lastTime))
            if dt > 0 {
                // Filter touch jitter, but let a fast sweep travel through several stops.
                let sample = abs(x - lastX) / max(dt, 1 / 240)
                speed += (sample - speed) * min(1, dt / 0.035)
            }
            lastTime = time
            lastX = x

            let raw = track.position(x - grabOffset)
            let fast = min(1, max(0, (speed - 100) / 460))
            let margin = min(0.075, 4 / track.step) * (1 - 0.7 * fast)
            // Crossing back requires a little extra travel, even when the finger
            // pauses or reverses exactly halfway between two stops.
            if raw > CGFloat(stop) + 0.5 + margin {
                stop = Int((raw - margin).rounded())
            } else if raw < CGFloat(stop) - 0.5 - margin {
                stop = Int((raw + margin).rounded())
            }

            // The magnetic pull and its slope reach zero before the midpoint.
            // The hysteresis above only changes the selected stop and haptic.
            let distance = (raw - raw.rounded()) * track.step
            let reach = min(26, 0.5 * track.step)
            let u = min(1, abs(distance) / reach)
            let falloff = (1 - u * u) * (1 - u * u)
            let pull = 0.78 * (1 - 0.86 * fast) * distance * falloff
            position = raw - pull / track.step
        }

        mutating func shouldImpact(track: Track, ending: Bool) -> Bool {
            guard stop != lastImpactStop else { return false }
            let remaining = abs(position - CGFloat(stop)) * track.step
            guard ending || (speed < 390 && remaining <= min(7, track.step * 0.14)) else { return false }
            lastImpactStop = stop
            return true
        }
    }

    private func labels(_ track: Track) -> some View {
        HStack(spacing: 0) {
            ForEach(levels.indices, id: \.self) { i in
                let level = levels[i]
                let active = selected == level
                let first = i == 0 && levels.count > 1
                let last = i == levels.count - 1 && levels.count > 1
                let end = track.center(0)
                let width = first || last ? end + track.step / 2 : track.step
                Button { select(level) } label: {
                    Text(verbatim: level.displayName)
                        .font(active ? PsycheTypography.labelMedium : PsycheTypography.bodySmall)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .foregroundStyle(active ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                        .frame(width: first || last ? 2 * end : (levels.count == 1 ? track.width : track.step))
                        .frame(width: levels.count == 1 ? track.width : width, height: Self.labelHeight,
                               alignment: first ? .leading : last ? .trailing : .center)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("bot.thinking." + level.rawValue)
            }
        }
    }

    // Sub-detent motion is local to this view. Only crossings update the session.
    private struct InteractiveRail: View {
        let track: Track
        let levels: [ThinkingLevel]
        @Binding var selection: ThinkingLevel?
        let select: (ThinkingLevel?) -> Void
        let paused: Bool
        @Environment(\.layoutDirection) private var direction
        @GestureState private var touching = false
        @State private var drag: DetentDrag?

        private var selectedIndex: Int? { selection.flatMap { levels.firstIndex(of: $0) } }

        var body: some View {
            let value = drag?.position ?? CGFloat(selectedIndex ?? 0)
            let rank = levels.count > 1 ? value / CGFloat(levels.count - 1) : 1
            return ThinkingGoldRail(track: track, paused: paused, rank: rank,
                                    stop: drag?.stop ?? selectedIndex, pressed: drag != nil)
            .frame(width: track.width, height: PsycheControlHeight.standard, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, active, _ in active = true }
                .onChanged { updateDrag($0, on: track, ending: false) }
                .onEnded { updateDrag($0, on: track, ending: true) })
            .onChange(of: touching) { active in
                // A cancelled gesture has no onEnded callback.
                if !active, drag != nil { drag = nil }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Thinking Level"))
            .accessibilityValue(Text(verbatim: selection?.displayName ?? levels.first?.displayName ?? ThinkingLevel.low.displayName))
            .accessibilityAdjustableAction { adjustment in
                let index = selectedIndex ?? -1
                let next = adjustment == .increment ? index + 1 : index - 1
                if levels.indices.contains(next) { select(levels[next]) }
            }
            .accessibilityIdentifier("bot.thinking.slider")
        }

        private func updateDrag(_ input: DragGesture.Value, on track: Track, ending: Bool) {
            func logicalX(_ point: CGPoint) -> CGFloat {
                direction == .rightToLeft ? track.width - point.x : point.x
            }
            if drag == nil {
                // A zero-distance touch is also the start of a tap. Never move
                // the thumb to the touched location until a pan is established.
                if abs(input.translation.width) < 5 {
                    if ending, abs(input.translation.height) < 12 {
                        let stop = Int(track.position(logicalX(input.location)).rounded())
                        if levels.indices.contains(stop) { select(levels[stop]) }
                    }
                    return
                }
                PsycheHaptics.prepareEffort()
            }
            var current = drag ?? DetentDrag(start: logicalX(input.startLocation), time: input.time,
                                             selected: selectedIndex, track: track)
            current.move(to: logicalX(input.location), time: input.time, track: track)
            if current.shouldImpact(track: track, ending: ending) {
                PsycheHaptics.play(.effort(index: current.stop, count: levels.count))
                if !ending { PsycheHaptics.prepareEffort() }
            }
            if levels.indices.contains(current.stop), selection != levels[current.stop] {
                selection = levels[current.stop]
            }
            drag = ending ? nil : current
        }
    }

    private func select(_ level: ThinkingLevel?) {
        guard selection != level else { return }
        if let level, let index = levels.firstIndex(of: level) {
            PsycheHaptics.play(.effort(index: index, count: levels.count))
        } else {
            PsycheHaptics.play(.selection)
        }
        selection = level
    }
}
