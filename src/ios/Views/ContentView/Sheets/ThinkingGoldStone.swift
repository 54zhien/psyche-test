import SwiftUI
import UIKit

/// Marble and glow are cached alpha layers. Movement and light intensity
/// remain continuous. No masks, gradients or bitmaps are rebuilt per pulse.
struct ThinkingGoldStone: View, Equatable {
    let rank: CGFloat
    let light: CGFloat
    let pressed: Bool
    let dark: Bool
    var steady = false

    private final class Artwork {
        let face: UIImage
        let veins: UIImage
        init(face: UIImage, veins: UIImage) {
            self.face = face
            self.veins = veins
        }
    }

    private static let cache: NSCache<NSNumber, Artwork> = {
        let cache = NSCache<NSNumber, Artwork>()
        cache.countLimit = 50
        cache.totalCostLimit = 7 * 1024 * 1024
        return cache
    }()

    // A 32-pt stone has a small, reusable atlas. The first two frames
    // belong to the retired Off state. Even Low exposes the initial vein.
    private static let steps: CGFloat = 20
    private var step: Int { 3 + Int(((Self.steps - 3) * rank).rounded()) }
    private var strength: CGFloat { CGFloat(step) / Self.steps }
    private var artwork: Artwork {
        let key = NSNumber(value: step * 2 + (dark ? 1 : 0))
        if let cached = Self.cache.object(forKey: key) { return cached }
        let result = Artwork(face: render(), veins: renderLight())
        Self.cache.setObject(result, forKey: key, cost: 2 * 128 * 128 * 4)
        return result
    }

    static func prepareArtwork(rank: CGFloat, dark: Bool) {
        _ = Self(rank: rank, light: 0, pressed: false, dark: dark).artwork
    }

    @MainActor
    static func warmFrames(dark: Bool, whileIdle: () -> Bool) async {
        // Avoid a burst of renderer/shadow work during a tap or fast swipe.
        let count = Int(steps) - 3
        for i in (0...count).reversed() {
            let key = NSNumber(value: (i + 3) * 2 + (dark ? 1 : 0))
            guard cache.object(forKey: key) == nil else { continue }
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            guard whileIdle(), UIApplication.shared.applicationState == .active else { return }
            prepareArtwork(rank: CGFloat(i) / CGFloat(count), dark: dark)
        }
    }


    private static let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    private static let renderer: UIGraphicsImageRenderer = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.28
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: bounds, format: format)
    }()
    // Both passes sample exactly the same 128 px grain. Downsample the source
    // once, before starting the renderer that will draw the changing inlay.
    private static let marble: UIImage? = {
        guard let source = PsycheImageResources.uiImage("ThinkingMarble") else { return nil }
        return renderer.image { _ in source.draw(in: bounds) }
    }()
    private static let throat: CGPath = {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 0, y: 50), CGPoint(x: 4, y: 50),
                               CGPoint(x: 7, y: 47.8), CGPoint(x: 10.5, y: 43.35)])
        return path
    }()
    private static let tablet = polygon([
        (11,37), (16,20), (32,14), (36.5,10), (64,6), (79,13), (82,19), (88,21), (94,44),
        (90,52), (91,69), (75,84), (68,91), (47,94), (32,90), (25,85), (14,79), (6,57), (7,46)
    ])
    private static let gold: CGGradient? = {
        let stops: [UInt32] = [0xFDD635, 0xFFDE58, 0xBC871A, 0xFDD017, 0xFFF0A1, 0xC89B2A, 0xFFE779]
        let colors = stops.map { value -> CGColor in
            let red = CGFloat(value >> 16) / 255
            let green = CGFloat((value >> 8) & 255) / 255
            let blue = CGFloat(value & 255) / 255
            return UIColor(red: red, green: green, blue: blue, alpha: 1).cgColor
        }
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                          locations: [0, 0.18, 0.34, 0.5, 0.63, 0.8, 1])
    }()
    private static let patina = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [UIColor(red: 0.98, green: 0.85, blue: 0.57, alpha: 0.038).cgColor,
                 UIColor(white: 1, alpha: 0.068).cgColor, UIColor.clear.cgColor,
                 UIColor(red: 0.23, green: 0.13, blue: 0.02, alpha: 0.066).cgColor,
                 UIColor(red: 0.08, green: 0.05, blue: 0.02, alpha: 0.028).cgColor] as CFArray,
        locations: [0, 0.32, 0.5, 0.89, 1]
    )

    var body: some View {
        let layers = artwork
        // Low breathes slowly, the highest supported detent stays fully lit.
        let floor = 0.12 + 0.45 * rank * rank
        let luminance = steady ? 1 : min(1, floor + light * (0.25 + 0.14 * rank) + (pressed ? 0.06 : 0))
        ZStack {
            Image(uiImage: layers.face).renderingMode(.original)
                .resizable().interpolation(.high)
                .shadow(color: .black.opacity(0.11), radius: 1.2, y: 0.55)
            Image(uiImage: layers.veins).renderingMode(.original)
                .resizable().interpolation(.high)
                .opacity(Double(luminance))
        }
    }

    private func renderLight() -> UIImage {
        Self.renderer.image { context in
            guard strength > 0 else { return }
            let cg = context.cgContext
            cg.addPath(Self.tablet)
            cg.clip()
            let path = CGMutablePath()
            for vein in Self.veins where strength > vein.start {
                let fraction = min(1, (strength - vein.start) / (vein.end - vein.start))
                path.addPath(vein.prefix(fraction))
            }
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setShadow(offset: .zero, blur: 4.5, color: UIColor(red: 1, green: 0.68, blue: 0, alpha: 1).cgColor)
            cg.setStrokeColor(UIColor(red: 1, green: 0.79, blue: 0.12, alpha: 0.9).cgColor)
            cg.setLineWidth(1.55 + 2.65 * strength)
            cg.addPath(path)
            cg.strokePath()
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            cg.setStrokeColor(UIColor(red: 1, green: 0.98, blue: 0.77, alpha: 1).cgColor)
            cg.setLineWidth(0.76 + 0.92 * strength)
            cg.addPath(path)
            cg.strokePath()
        }
    }

    private func render() -> UIImage {
        let rank = strength
        let marble = Self.marble
        let split = rank > 0.42
        let face = Self.renderer.image { renderer in
            let cg = renderer.cgContext
            cg.saveGState()
            cg.addPath(Self.tablet)
            cg.clip()
            cg.setFillColor(UIColor(white: 0.88, alpha: 1).cgColor)
            cg.fill(Self.bounds)
            marble?.draw(in: Self.bounds)
            if !dark {
                cg.setFillColor(UIColor(red: 0.39, green: 0.36, blue: 0.29, alpha: 0.11).cgColor)
                cg.fill(Self.bounds)
            }
            if rank > 0 {
                cg.saveGState()
                drawVeins(in: cg)
                cg.restoreGState()
            }
            // A very thin surface wash ties the inlay to the grain underneath.
            if let patina = Self.patina {
                let x = rank * 33
                cg.drawLinearGradient(patina, start: CGPoint(x: x, y: 0), end: CGPoint(x: x + 68, y: 85),
                                      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            marble?.draw(in: Self.bounds, blendMode: .normal, alpha: 0.05)
            cg.restoreGState()
            if !split, rank > 0 { drawThroat(in: cg) }
        }
        guard split else { return face }
        return Self.renderer.image { renderer in
            let cg = renderer.cgContext
            for shard in Self.shards {
                let opening = 0.63 * smooth(shard.begins, 0.998, rank)
                cg.saveGState()
                cg.translateBy(x: shard.dx * opening, y: shard.dy * opening)
                cg.addPath(shard.mask)
                cg.clip()
                face.draw(in: Self.bounds)
                let tint = shard.shade < 0 ? UIColor(red: 0.41, green: 0.35, blue: 0.25, alpha: 1) : .white
                cg.setFillColor(tint.withAlphaComponent(abs(shard.shade) * opening * 1.6).cgColor)
                cg.setBlendMode(.sourceAtop)
                cg.fill(Self.bounds)
                cg.restoreGState()
            }
            drawThroat(in: cg)
        }
    }

    private func drawThroat(in cg: CGContext) {
        let rank = strength
        cg.setAlpha(smooth(0.008, 0.08, rank))
        cg.setLineCap(.round)
        cg.setStrokeColor(UIColor(red: dark ? 0.95 : 0.80, green: dark ? 0.76 : 0.64, blue: 0.22, alpha: 1).cgColor)
        cg.setLineWidth(2.26 + rank * 1.25)
        cg.addPath(Self.throat)
        cg.strokePath()
        cg.setStrokeColor(UIColor(red: 1, green: 0.88, blue: 0.33, alpha: 1).cgColor)
        cg.setLineWidth(1.16 + rank * 0.88)
        cg.addPath(Self.throat)
        cg.strokePath()
    }

    private func drawVeins(in cg: CGContext) {
        let rank = strength
        var strokes: [(CGPath, CGFloat)] = []
        strokes.reserveCapacity(Self.veins.count)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.setStrokeColor(UIColor(red: 0.57, green: 0.46, blue: 0.20, alpha: 1).cgColor)
        for vein in Self.veins where rank > vein.start {
            let f = min(1, (rank - vein.start) / (vein.end - vein.start))
            let cut = vein.prefix(f)
            let width = vein.weight * (0.77 + 0.7 * rank) * (0.72 + 0.28 * f)
            cg.setLineWidth(width + 0.54 * f)
            cg.addPath(cut)
            cg.strokePath()
            strokes.append((cut, width * 0.84))
        }
        // Stroke straight into a single small alpha mask. Expanding each
        // jagged path into a new polygon for clipping was costly during drags.
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        for (path, width) in strokes {
            cg.setLineWidth(width)
            cg.addPath(path)
            cg.strokePath()
        }
        if let gold = Self.gold {
            cg.setBlendMode(.sourceIn)
            cg.drawLinearGradient(gold, start: CGPoint(x: 0, y: 45), end: CGPoint(x: 83, y: 31),
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        cg.endTransparencyLayer()
    }

    private func smooth(_ start: CGFloat, _ end: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, (value - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    private static func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        return path
    }

    // Keep the original joints so adjacent pieces always use the very same
    // jagged edge, including when the user reverses midway through a fracture.
    private struct Fault {
        let points: [CGPoint]
        let joints: [Int]

        init(_ seed: Int, _ anchors: [(CGFloat, CGFloat)]) {
            var vertices = [CGPoint(x: anchors[0].0, y: anchors[0].1)]
            var indices = [0]
            func split(_ a: CGPoint, _ b: CGPoint, _ key: Double, _ depth: Int) {
                let dx = b.x - a.x, dy = b.y - a.y
                guard dx * dx + dy * dy >= 2.1, depth <= 6 else {
                    vertices.append(b)
                    return
                }
                let fraction = 0.35 + 0.28 * thinkingNoise(key * 7.5 + 93)
                let jitter = (thinkingNoise(key * 21.3 + 88) - 0.5) * 0.3
                let mid = CGPoint(x: a.x + dx * fraction + dy * jitter,
                                  y: a.y + dy * fraction - dx * jitter)
                split(a, mid, key * 2.16 + 0.17, depth + 1)
                split(mid, b, key * 1.77 + 3, depth + 1)
            }
            for i in 1..<anchors.count {
                let p = CGPoint(x: anchors[i].0, y: anchors[i].1)
                split(vertices[vertices.count - 1], p, Double(seed * 18 + 11 + i), 0)
                indices.append(vertices.count - 1)
            }
            points = vertices
            joints = indices
        }

        func run(_ from: Int = 0, _ to: Int? = nil) -> [CGPoint] {
            let a = joints[from], b = joints[to ?? (joints.count - 1)]
            if a > b { return Array(points[b...a].reversed()) }
            return Array(points[a...b])
        }
    }

    private static let faults: [Fault] = [
        Fault(0, [(9,12),(24,26),(24,34),(32,39),(34,47),(48,56)]),
        Fault(1, [(48,56),(46,63),(51,71),(47,80),(48,87),(40,103)]),
        Fault(2, [(48,56),(57,50),(59,44),(69,40),(73,29),(72,18),(84,6)]),
        Fault(3, [(32,39),(19,43),(15,42),(-3,46)]),
        Fault(4, [(59,44),(55,29),(50,25),(52,18),(45,-1)]),
        Fault(5, [(51,71),(65,68),(76,76),(94,81)]),
        Fault(6, [(69,40),(79,44),(91,40),(106,42)]),
        Fault(7, [(46,63),(25,65),(22,72),(5,81)]),
        Fault(8, [(76,76),(72,87),(78,96)]),
        Fault(9, [(24,26),(33,21),(35,16),(30,3)]),
        Fault(10, [(25,65),(18,60),(15,51)]),
        Fault(11, [(79,44),(81,52),(75,59),(76,66)]),
        Fault(12, [(47,80),(39,78),(29,85),(26,97)]),
        Fault(13, [(57,50),(69,54),(68,62),(65,68)]),
        Fault(14, [(73,29),(85,30),(89,23)])
    ]

    private struct Vein {
        let start: CGFloat
        let end: CGFloat
        let weight: CGFloat
        let vertices: [CGPoint]
        let fullPath: CGPath

        init(_ start: CGFloat, _ end: CGFloat, _ weight: CGFloat, _ path: [CGPoint]) {
            self.start = start
            self.end = end
            self.weight = weight
            vertices = path
            let complete = CGMutablePath()
            complete.addLines(between: path)
            fullPath = complete
        }

        func prefix(_ amount: CGFloat) -> CGPath {
            if amount >= 1 { return fullPath }
            let path = CGMutablePath()
            let pos = CGFloat(vertices.count - 1) * amount
            let last = Int(pos)
            path.move(to: vertices[0])
            for vertex in vertices.dropFirst().prefix(last) { path.addLine(to: vertex) }
            if last + 1 < vertices.count {
                let a = vertices[last], b = vertices[last + 1], f = pos - CGFloat(last)
                path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
            }
            return path
        }
    }

    /// Each span is the amount of effort required to fill one branch. Reading
    /// the spans backwards closes the fine branches before closing the root.
    private static let veins: [Vein] = [
        Vein(0, 0.19, 2.58, faults[3].run(3, 0)),
        Vein(0.13, 0.31, 2.08, faults[0].run(3)),
        Vein(0.18, 0.49, 2.10, faults[0].run(3, 0)),
        Vein(0.29, 0.63, 2.22, faults[1].points),
        Vein(0.29, 0.69, 2.18, faults[2].points),
        Vein(0.36, 0.79, 1.30, faults[4].points),
        Vein(0.46, 0.81, 1.60, faults[5].points),
        Vein(0.54, 0.87, 1.60, faults[6].points),
        Vein(0.58, 0.94, 1.40, faults[7].points),
        Vein(0.64, 0.96, 1.04, faults[8].points),
        Vein(0.64, 0.94, 0.72, faults[9].points),
        Vein(0.68, 0.99, 0.76, faults[10].points),
        Vein(0.73, 0.99, 0.65, faults[11].points),
        Vein(0.76, 0.99, 0.82, faults[12].points),
        Vein(0.79, 1, 0.55, faults[13].points),
        Vein(0.79, 0.99, 0.47, faults[14].points)
    ]

    private struct Shard {
        let dx: CGFloat
        let dy: CGFloat
        let begins: CGFloat
        let shade: CGFloat
        let mask: CGPath

        init(_ dx: CGFloat, _ dy: CGFloat, _ begins: CGFloat, _ shade: CGFloat, _ edges: [CGPoint]...) {
            self.dx = dx
            self.dy = dy
            self.begins = begins
            self.shade = shade
            let path = CGMutablePath()
            path.addLines(between: edges.flatMap { $0 })
            path.closeSubpath()
            mask = path
        }
    }

    private static let shards: [Shard] = {
        let f = faults
        func via(_ x: CGFloat, _ y: CGFloat) -> [CGPoint] { [CGPoint(x: x, y: y)] }
        return [
            Shard(-2.8, -3.2, 0.69, -0.02, f[0].run(1,0), via(4,-4), f[9].run(3,0)),
            Shard(-0.8, -3, 0.46, 0.05, f[9].run(), f[4].run(4,0), f[2].run(2,0), f[0].run(5,1)),
            Shard(1.9, -2.7, 0.57, -0.055, f[4].run(), via(73,-5), f[2].run(6,2)),
            Shard(3.4, -1.2, 0.65, 0.07, f[2].run(3), via(105,12), f[6].run(3,0)),
            Shard(3.3, 1.05, 0.54, -0.08, f[6].run(), via(104,84), f[5].run(3,0), f[1].run(2,0), f[2].run(0,3)),
            Shard(2.9, 3.75, 0.72, 0.10, f[5].run(2), via(96,95), f[8].run(2,0)),
            Shard(0.6, 3.25, 0.54, -0.03, f[5].run(0,2), f[8].run(), via(70,104), f[1].run(5,2)),
            Shard(-2, 3.8, 0.79, 0.035, f[1].run(3), f[12].run(3,0)),
            Shard(-3.7, 2.8, 0.64, -0.075, f[12].run(), via(8,101), f[7].run(3,0), f[1].run(1,3)),
            Shard(-3.4, 0.5, 0.49, 0.08, f[7].run(), via(-5,70), f[3].run(3,0), f[0].run(3), f[1].run(0,1)),
            Shard(-3.5, -1.5, 0.42, -0.06, f[3].run(), via(-3,13), f[0].run(0,3))
        ]
    }()
}
