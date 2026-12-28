import SwiftUI
import CoreText

/// Keep the backing surface at track size, including at the lowest stop.
/// Each frame clips its own drawing to the live edge of the stone.
struct ThinkingGoldStream: View {
    let width: CGFloat
    let track: BotThinkingControl.Track
    let rank: CGFloat
    let distance: CGFloat
    let outflowPhase: CGFloat
    let withdrawal: CGFloat?
    let mirrored: Bool
    @Environment(\.colorScheme) private var scheme

    private static let gold = Color(red: 0.99, green: 0.82, blue: 0.09)
    private static let pale = Color(red: 1, green: 0.92, blue: 0.61)
    private static let ochre = Color(red: 0.78, green: 0.60, blue: 0.11)
    private static let front = Array("ΨΥΧΗΝΟΥΣΜΗΤΙΣΣΟΦΙΑΛΟΓΟΣΝΟΗΣΙΣ".utf16)
    private static let back = Array("αβγδεζηθικλμνξοπρστυφχψω".utf16)

    /// Sample actual letter shapes just once. During a melt each speck leaves
    /// the stroke it belongs to, rather than spawning in a rectangular cloud.
    private struct Glyph {
        struct Speck {
            let point: CGPoint
            let delay: CGFloat
            let drift: CGFloat
        }

        let outline: Path
        let specks: [Speck]

        init?(_ character: UInt16, font preferred: CTFont) {
            var code = character
            var glyph = CGGlyph()
            let text = String(decoding: [character], as: UTF16.self) as CFString
            let font = CTFontCreateForString(preferred, text, CFRange(location: 0, length: 1))
            guard CTFontGetGlyphsForCharacters(font, &code, &glyph, 1), glyph != 0,
                  let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
            let bounds = path.boundingBoxOfPath
            let center = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -bounds.midX, ty: bounds.midY)
            let shape = Path(path).applying(center)
            outline = shape
            var pixels = [Speck]()
            // Rasterize each outline once. Thousands of independent path
            // containment queries used to block the first drag out of Low.
            if let mask = CGContext(data: nil, width: 23, height: 19, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = mask.data {
                mask.clear(CGRect(x: 0, y: 0, width: 23, height: 19))
                mask.setShouldAntialias(false)
                mask.translateBy(x: 11.5, y: 9.5)
                mask.scaleBy(x: 1 / 0.65, y: 1 / 0.65)
                mask.setFillColor(gray: 1, alpha: 1)
                mask.addPath(shape.cgPath)
                mask.fillPath()
                let bytes = data.assumingMemoryBound(to: UInt8.self)
                for row in 0..<19 {
                    for column in 0..<23 where bytes[row * mask.bytesPerRow + column] > 0 {
                        let point = CGPoint(x: CGFloat(column - 11) * 0.65, y: CGFloat(row - 9) * 0.65)
                        let seed = Double(row * 23 + column)
                        if (row + column).isMultiple(of: 2) {
                            pixels.append(Speck(point: point, delay: thinkingNoise(seed * 1.57 + 63),
                                                drift: thinkingNoise(seed + 441)))
                        }
                    }
                }
            }
            // Sample across the whole glyph, including its lower strokes.
            specks = pixels.count <= 40 ? pixels : (0..<40).map { pixels[($0 * pixels.count + pixels.count / 2) / 40] }
        }
    }

    private static let glyphs: [UInt16: Glyph] = {
        let font = CTFontCreateWithName("Georgia-Bold" as CFString, 12, nil)
        var cache = [UInt16: Glyph]()
        for code in Set(front + back) { cache[code] = Glyph(code, font: font) }
        return cache
    }()

    private struct Particle {
        let start: CGFloat
        let height: CGFloat
        let multiplier: CGFloat
        let radius: CGFloat
        let opacity: CGFloat

        init(_ index: Int) {
            let i = Double(index)
            start = CGFloat((i * 0.61803398875 + 0.137).truncatingRemainder(dividingBy: 1))
            height = 2 * thinkingNoise(i * 5 + 1) - 1
            multiplier = CGFloat(ThinkingFlow.multiplier(index: index))
            radius = 0.27 + 0.56 * thinkingNoise(i * 5 + 2)
            opacity = 0.21 + 0.74 * thinkingNoise(i * 5 + 3)
        }
    }

    private static let particles = (0..<1024).map(Particle.init)
    private static let streamGradient = Gradient(colors: [
        gold.opacity(0), gold.opacity(0.42), gold.opacity(0.92), pale
    ])

    /// A handful of independent fills, even at the highest level. No grain
    /// inherits the model's effort hue from the surrounding SwiftUI hierarchy.
    private struct Dust {
        private let layers = (0..<6).map { _ in CGMutablePath() }

        func add(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ opacity: CGFloat, tail: CGFloat = 0) {
            guard opacity > 0.018, r > 0 else { return }
            let bin = min(5, Int(opacity * 6))
            let size = r * min(1, opacity * 10)
            if size < 0.78, tail == 0 {
                // An equal-area square avoids four curves per subpoint speck.
                let d = size * 0.886
                layers[bin].addRect(CGRect(x: x - d, y: y - d, width: 2 * d, height: 2 * d))
            } else {
                let rect = CGRect(x: x - size - tail, y: y - size, width: 2 * size + tail, height: 2 * size)
                layers[bin].addEllipse(in: rect)
            }
        }

        func draw(_ context: GraphicsContext, dark: Bool) {
            var paint = context
            for (i, layer) in layers.enumerated() where !layer.isEmpty {
                let tint: Color
                switch i {
                case 0, 2: tint = dark ? ThinkingGoldStream.gold : ThinkingGoldStream.ochre
                case 4: tint = dark ? ThinkingGoldStream.pale : ThinkingGoldStream.ochre
                default: tint = ThinkingGoldStream.gold
                }
                paint.opacity = (Double(i) + 0.6) / 6
                paint.fill(Path(layer), with: .color(tint))
            }
        }
    }

    /// Horizontal control points are exactly 1/3 and 2/3 of the span.
    /// x is therefore linear in t. Glyphs, debris and the stroke all sample
    /// this same cubic instead of aiming independently at a random mouth.
    private struct Channels {
        struct Lane {
            let offset: CGFloat
            let opacity: CGFloat
        }
        let start: CGFloat
        let length: CGFloat
        let middle: CGFloat
        let lanes: [Lane]
        private let targets: [CGFloat]
        let entry: CGFloat
        let bend: CGFloat
        let neck: CGFloat
        let exit: CGFloat

        init(end: CGFloat, middle: CGFloat, count: Int, rank: CGFloat, distance: CGFloat) {
            self.middle = middle
            length = min(end * 0.68, 30 + 28 * rank)
            start = end - length
            let half = CGFloat(max(3, count) - 1) * rank / 2
            let outer = max(1, half)
            entry = min(10.5, 14 / outer)
            exit = min(3.8, 6.2 / outer)
            let phase = distance * 0.024
            bend = entry * (1.11 + 0.13 * sin(phase))
            neck = exit * (1.08 + 0.24 * cos(phase))
            // Even counts straddle the centre, odd counts include it. Both
            // sides breathe in mirror image, including between detents.
            let pairs = Int(ceil(half))
            var active = [Lane]()
            active.reserveCapacity(2 * pairs + 1)
            for i in 0..<pairs {
                let offset = half - CGFloat(i)
                let opacity = smooth(0, 0.4, offset)
                if opacity > 0.01 { active.append(Lane(offset: -offset, opacity: opacity)) }
            }
            let centre = 1 - smooth(0, 0.43, abs(half - half.rounded()))
            let leftCount = active.count
            if centre > 0.01 { active.append(Lane(offset: 0, opacity: centre)) }
            for i in (0..<leftCount).reversed() {
                let left = active[i]
                active.append(Lane(offset: -left.offset, opacity: left.opacity))
            }
            lanes = active
            let bright = active.filter { $0.opacity >= 0.45 }.map(\.offset)
            targets = bright.isEmpty ? [0] : bright
        }

        func fraction(_ x: CGFloat) -> CGFloat {
            min(1, max(0, (x - start) / max(1, length)))
        }

        func lane(for spread: CGFloat) -> CGFloat {
            let i = Int((spread + 1) * 0.5 * CGFloat(targets.count))
            return targets[min(targets.count - 1, max(0, i))]
        }

        func y(_ t: CGFloat, lane: CGFloat) -> CGFloat {
            let u = 1 - t
            let gap = u*u * (u * entry + 3*t * bend) + t*t * (3*u * neck + t * exit)
            return middle + lane * gap
        }
    }

    private struct Field {
        let width: CGFloat
        let trackWidth: CGFloat
        let middle: CGFloat
        let rank: CGFloat
        let distance: CGFloat
        let ink: Color
        let draining: CGFloat
        let peak: CGFloat
        let channels: Channels

        func wave(_ x: CGFloat) -> CGFloat {
            let bend = sin(x * 0.043 - distance * 0.016 + 0.6)
            return bend * (1.4 + 2.8 * rank) + 0.83 * sin(x * 0.079 - distance * 0.007)
        }
    }

    var body: some View {
        Canvas { context, size in
            let exposed = min(width, size.width)
            guard size.width > 0, size.height > 0 else { return }
            let count = track.count
            if count > 1, rank < 1 {
                var stops = Path()
                for i in 1..<count where track.center(CGFloat(i)) > exposed + track.radius {
                    let x = track.center(CGFloat(i))
                    stops.addEllipse(in: CGRect(x: x - 2, y: size.height / 2 - 2, width: 4, height: 4))
                }
                context.fill(stops, with: .color(PsycheColors.textTertiary.opacity(0.55)))
            }
            guard exposed > 0 else { return }
            // Extend through the stone's transparent bevel, underneath its face.
            let end = min(size.width, exposed + 7)
            var incoming = context
            incoming.clip(to: Path(CGRect(x: 0, y: 0, width: end, height: size.height)))
            let dark = scheme == .dark
            let draining = withdrawal.map { smooth(0, 0.12, $0) * (1 - smooth(0.58, 1, $0)) } ?? 0
            let channels = Channels(end: end, middle: size.height / 2, count: count,
                                    rank: rank, distance: distance)
            let field = Field(width: end, trackWidth: size.width, middle: size.height / 2,
                              rank: rank, distance: distance,
                              ink: EffortHue.ink(rank: rank, count: count, dark: dark),
                              draining: draining, peak: rank * rank * rank * rank, channels: channels)
            let dust = Dust()
            drawField(field, dust: dust)
            drawMouth(incoming, field, dust: dust)
            drawGlyphs(incoming, field, distant: true, dust: dust)
            drawGlyphs(incoming, field, distant: false, dust: dust)
            drawOutflow(center: exposed + track.radius, field: field, dust: dust)
            dust.draw(context, dark: dark)
        }
        .onAppear { Self.prepareArtwork() }
    }

    static func prepareArtwork() {
        _ = glyphs
        _ = particles
    }

    private func drawField(_ f: Field, dust: Dust) {
        // Seed positions in screen space so a growing rail reveals existing
        // particles rather than stretching the entire stream. Tail highlights
        // share the glyph curves, leaving fewer diffuse paths to rasterize.
        let span = min(f.trackWidth, CGFloat(Self.particles.count))
        let count = span * (0.29 + 0.48 * f.rank + 0.22 * f.peak)
        for (i, p) in Self.particles.prefix(Int(ceil(count))).enumerated() {
            let x = (p.start * f.trackWidth + f.distance * p.multiplier)
                .truncatingRemainder(dividingBy: f.trackWidth)
            guard x < f.width else { continue }
            let t = f.channels.fraction(x)
            let pull = smooth(0, 0.64, t)
            var y = f.middle
            if pull < 1 {
                let spread = p.height * (5.2 + 8.4 * f.rank)
                y += spread + f.wave(x) * 0.49
            }
            if pull > 0 {
                let lane = f.channels.lane(for: p.height)
                y += (f.channels.y(t, lane: lane) - y) * pull
            }
            let alpha = p.opacity * smooth(0, 10, x) * min(1, count - CGFloat(i))
            let light = (0.61 + 0.22 * f.peak + 0.23 * pull) * (1 - pull * f.draining)
            let tail = i.isMultiple(of: 5) ? f.peak * (1 - pull * 0.8) * 3 : 0
            dust.add(x, y, p.radius * (1.08 + 0.19 * f.peak), alpha * light, tail: tail)
        }
    }

    private func drawGlyphs(_ context: GraphicsContext, _ f: Field, distant: Bool, dust: Dust) {
        let density = distant ? f.rank * 0.83 - 0.19 : 1
        guard density > 0 else { return }
        let alphabet = distant ? Self.back : Self.front
        let spacing: CGFloat = distant ? 20.5 : 16.4
        let travel = distant ? f.distance * 0.47 + 6 : f.distance * 0.79
        let passed = Int(floor(travel / spacing))
        let phase = travel.truncatingRemainder(dividingBy: spacing)
        for column in -1...Int(ceil(f.width / spacing)) {
            let id = column - passed
            let seed = Double(id) + (distant ? 15.463 : 0.115)
            let order = seed * 0.61803398875
            let jitter = (thinkingNoise(seed * 19) - 0.5) * (distant ? 9.6 : 5.4)
            let x = CGFloat(column) * spacing + phase + jitter
            guard x > 0, x < f.width else { continue }
            // Every foreground letter makes the entire trip, even at Low.
            let presence = distant ? smooth(0, 0.13, density - CGFloat(order - floor(order))) : 1
            guard presence > 0 else { continue }
            let index = (id % alphabet.count + alphabet.count) % alphabet.count
            guard let glyph = Self.glyphs[alphabet[index]] else { continue }
            let depth = thinkingNoise(seed * 23.9)
            let spread = 2 * thinkingNoise(seed * 37.1) - 1
            let scatter: CGFloat = distant ? (spread < 0 ? -1 : 1) * (9 + 4.2 * abs(spread))
                                           : spread * (3.35 + 3.45 * f.rank)
            let lane = f.channels.lane(for: spread)
            let t = f.channels.fraction(x)
            let pull = smooth(0, 0.48, t)
            let y0 = f.middle + scatter + f.wave(x) * (distant ? 0.39 : 0.84)
            let y = y0 + (f.channels.y(t, lane: lane) - y0) * pull
            let scale: CGFloat = distant ? 0.53 + 0.21 * depth : 0.79 + 0.3 * depth + 0.08 * f.rank
            let opacity = presence * smooth(0, 9, x) * (distant ? 0.2 + 0.24 * depth : 0.65 + 0.34 * depth)
            let angle = (thinkingNoise(seed * 13) - 0.5) * (distant ? 0.58 : 0.39) * (1 - pull)
            let weight = opacity * (1 - pull * f.draining)
            let molten = smooth(0.04, 0.34, t)
            let shrink = 1 - 0.82 * smooth(0.29, 0.90, t)
            if t < 0.83 {
                var letter = context
                letter.translateBy(x: x, y: y)
                letter.rotate(by: .radians(Double(angle)))
                letter.scaleBy(x: (mirrored ? -1 : 1) * scale * shrink, y: scale * shrink)
                let solid = weight * (1 - smooth(0.49, 0.83, t))
                if molten < 1 {
                    letter.opacity = Double(solid * (1 - molten))
                    letter.fill(glyph.outline, with: .color(f.ink))
                }
                if molten > 0 {
                    letter.opacity = Double(solid * molten)
                    letter.fill(glyph.outline, with: .color(Self.gold))
                }
            }
            guard t > 0.38 else { continue }
            // Break the *glyph outline* into gold flecks. Each fleck samples
            // its parent's curve at its own x, right through the stone edge.
            let alpha = weight * smooth(0.38, 0.64, t)
            for p in glyph.specks {
                let s = smooth(0.38 + 0.15 * p.delay, 0.89, t)
                let dx = p.point.x * scale * (mirrored ? -1 : 1) * shrink
                let glide: CGFloat = 1.3 + 5.5 * p.drift
                let px = x + dx * (1 - s) + s * glide
                guard px < f.width else { continue }
                let startY = y + p.point.y * scale * shrink
                let target = f.channels.y(f.channels.fraction(px), lane: lane)
                let py = startY + (target - startY) * s
                dust.add(px, py, (0.47 + 0.25 * p.drift) * scale * (1 - 0.3 * s),
                         alpha * (1 - 0.18 * s) * smooth(0, 2, f.width - px))
            }
        }
    }

    // Each grain starts on the marble's right semicircle. Let it drift away
    // from that point along the normal, with less room vertically than across.
    private func drawOutflow(center: CGFloat, field: Field, dust: Dust) {
        let rim = track.radius * 0.85
        let reach = min(field.trackWidth - center - rim, 24 + 16 * field.rank)
        guard reach > 0 else { return }
        let rise = max(0, field.middle - rim - 1.5)
        let count = 20 + 24 * field.rank
        for (i, p) in Self.particles[72..<116].enumerated() {
            guard CGFloat(i) < count else { break }
            let t = (p.start + outflowPhase * p.multiplier).truncatingRemainder(dividingBy: 1)
            let age = t * (1.3 - 0.3 * t)
            let angle = p.height * (.pi / 2)
            let dx = cos(angle)
            let dy = sin(angle)
            let drift = (2 * p.opacity - 1) * sin(.pi * t) * 2.2
            let x = center + dx * (rim + reach * age * (0.58 + 0.48 * p.radius))
            let y = field.middle + dy * (rim + rise * age) + dx * drift
            let fade = smooth(0, 0.09, t) * (1 - smooth(0.22, 1, t))
            let opacity = fade * min(1, count - CGFloat(i)) * (0.36 + 0.59 * p.opacity)
            dust.add(x, y, p.radius + 0.17, opacity)
        }
    }

    private func drawMouth(_ context: GraphicsContext, _ f: Field, dust: Dust) {
        let bundle = f.channels
        let force = min(1, f.width / 18) * (1 - 0.55 * f.draining)
        for (i, lane) in bundle.lanes.enumerated() {
            let offset = lane.offset
            let a = CGPoint(x: bundle.start, y: bundle.middle + offset * bundle.entry)
            let b = CGPoint(x: bundle.start + bundle.length / 3, y: bundle.middle + offset * bundle.bend)
            let c = CGPoint(x: f.width - bundle.length / 3, y: bundle.middle + offset * bundle.neck)
            let d = CGPoint(x: f.width, y: bundle.middle + offset * bundle.exit)
            var path = Path()
            path.move(to: a)
            path.addCurve(to: d, control1: b, control2: c)
            var line = context
            line.opacity = Double(force * lane.opacity)
            line.stroke(path, with: .linearGradient(Self.streamGradient, startPoint: a, endPoint: d),
                        lineWidth: 0.66 + 0.26 * f.rank)
            for p in Self.particles[(i * 4)..<(i * 4 + 4)] {
                let u = (p.start + f.distance * 0.012 * p.multiplier).truncatingRemainder(dividingBy: 1)
                let x = bundle.start + bundle.length * u
                dust.add(x, bundle.y(u, lane: offset), 0.49 + p.radius * 0.58,
                         force * lane.opacity * (0.22 + u * 0.78), tail: f.rank * 1.4)
            }
        }
        guard let phase = withdrawal else { return }
        // The reverse pulse starts inside the stone and fans out only into
        // the still selected region. No free particle can cross the thumb.
        let reach = min(f.width, 48 + 18 * f.rank)
        for p in Self.particles.prefix(54) {
            let t = (phase - p.start * 0.31) / 0.69
            guard t > 0, t < 1 else { continue }
            let travel = t * (2 - t)
            let x = f.width - reach * travel * (0.51 + 0.49 * p.opacity)
            let y = f.middle + p.height * (2 + 10 * travel) + sin(t * 6 + p.start * 7) * travel
            let fade = (1 - smooth(0.45, 1, t)) * smooth(0, 6, x)
            dust.add(x, y, p.radius + 0.26, fade * (0.52 + p.opacity * 0.48))
        }
    }
}

private func smooth(_ lower: CGFloat, _ upper: CGFloat, _ value: CGFloat) -> CGFloat {
    let t = min(1, max(0, (value - lower) / (upper - lower)))
    return t * t * (3 - 2 * t)
}
