import SwiftUI

// OlympusMotion.bin stores an ellipse as the centre and two axis tips.
// Cubics avoid a dependency on CoreGraphics transforms in the Cloud renderer.
struct VectorInk {
    let role: Int
    let opacity: Double
    let stroke: CGFloat
    let data: [CGFloat]

    func path(scale: CGFloat, centre: CGFloat) -> Path {
        var index = 0
        var path = Path()
        func point() -> CGPoint {
            let p = CGPoint(x: centre + data[index] * scale, y: centre + data[index + 1] * scale)
            index += 2
            return p
        }
        while index < data.count {
            let command = Int(data[index])
            index += 1
            switch command {
            case 0: path.move(to: point())
            case 1: path.addLine(to: point())
            case 2:
                let a = point(), b = point()
                path.addCurve(to: point(), control1: a, control2: b)
            case 3:
                let a = point()
                path.addQuadCurve(to: point(), control: a)
            case 4: path.closeSubpath()
            case 5:
                let c = point(), a = point(), b = point()
                func at(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                    let x = c.x + u * (a.x - c.x) + v * (b.x - c.x)
                    let y = c.y + u * (a.y - c.y) + v * (b.y - c.y)
                    return CGPoint(x: x, y: y)
                }
                let k: CGFloat = 0.55228475
                path.move(to: at(1, 0))
                path.addCurve(to: at(0, 1), control1: at(1, k), control2: at(k, 1))
                path.addCurve(to: at(-1, 0), control1: at(-k, 1), control2: at(-1, k))
                path.addCurve(to: at(0, -1), control1: at(-1, -k), control2: at(-k, -1))
                path.addCurve(to: at(1, 0), control1: at(k, -1), control2: at(1, -k))
                path.closeSubpath()
            default: return path
            }
        }
        return path
    }
}

struct HomeVector: View {
    let name: String
    let side: CGFloat
    let palette: HomePalette
    var isIcon = false
    var outlineWidth: CGFloat = 0

    var body: some View {
        let parts = HomeArtwork.paths(name)
        let scale = isIcon ? side / 24 : 1.34 * side / 316
        let ink = isIcon ? palette.ink : HomeArtwork.ink(name)
        ZStack {
            ForEach(0..<parts.count, id: \.self) { index in
                let part = parts[index]
                let tint = part.role == 0 ? ink : Color.white
                let shape = part.path(scale: scale, centre: isIcon ? 0 : side / 2)
                if outlineWidth > 0 {
                    if part.role == 0 {
                        shape.stroke(Color.black, style: StrokeStyle(lineWidth: part.stroke * scale + 2 * outlineWidth, lineCap: .round, lineJoin: .round))
                            .opacity(part.opacity)
                    }
                } else if part.stroke > 0 {
                    shape.stroke(tint, style: StrokeStyle(lineWidth: part.stroke * scale, lineCap: .round, lineJoin: .round))
                        .opacity(part.opacity)
                        .blendMode(part.role == 2 ? .destinationOut : .normal)
                } else {
                    shape.fill(tint).opacity(part.opacity)
                        .blendMode(part.role == 2 ? .destinationOut : .normal)
                }
            }
        }
        .frame(width: side, height: side)
        .compositingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct RosterPortrait: View {
    let faces: [String]
    let side: CGFloat
    let palette: HomePalette

    var body: some View {
        if faces.count == 1 {
            HomeVector(name: faces[0], side: side, palette: palette)
        } else {
            let small = side * (faces.count == 2 ? 0.66 : 0.55)
            let shift = side * 0.20
            ZStack {
                ForEach(0..<min(faces.count, 3), id: \.self) { index in
                    let x: CGFloat = index == 2 ? 0 : (index == 0 ? -shift : shift)
                    let y: CGFloat = index == 0 || (index == 1 && faces.count > 2) ? -shift : shift
                    if index > 0 {
                        HomeVector(name: faces[index], side: small, palette: palette,
                                   outlineWidth: HomeDockMetrics.avatarRingWidth(for: small))
                            .offset(x: x, y: y)
                            .blendMode(.destinationOut)
                    }
                    HomeVector(name: faces[index], side: small, palette: palette)
                        .offset(x: x, y: y)
                }
            }
            .frame(width: side, height: side)
            .compositingGroup()
        }
    }
}

// Reuse the app's actual eight-column elevation. Batch all the dots into
// a single Path so a scroll does not create thousands of SwiftUI views.
struct HomeTempleDrawing: View {
    let palette: HomePalette
    private static let dots: Path = {
        var path = Path()
        // Use the same distribution as a 390 pt wide iPhone. Encode the
        // particle intensity in its area instead of a separate GPU uniform.
        for dot in HomeTempleGeometry.points(width: 390, topInset: 0) {
            let r = dot.radius * sqrt(dot.alpha) * (1 - min(1, dot.y / 196) * 0.42)
            path.addEllipse(in: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r))
        }
        return path
    }()

    var body: some View {
        GeometryReader { proxy in
            HomeTempleDrawing.dots
                .fill(HomeTempleGeometry.ink(dark: palette.dark))
                .frame(width: 390, height: 235)
                .scaleEffect(HomeTempleGeometry.scale(for: proxy.size.width) / 1.25, anchor: .top)
                .opacity(palette.dark ? 0.76 : 0.65)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
