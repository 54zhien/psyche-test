// Generated from HomeTemple.swift and HomeTemple.metal by project.py.
import SwiftUI
import MetalKit

/// Resolve the pinned strip in the background's coordinates. Dynamic Type, paging
/// and scrolling all change the boundary without changing the temple geometry.
struct HomeTempleStarBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct HomeTempleScene: ViewModifier {
    static let headroom: CGFloat = 44

    let visible: Bool
    let topInset: CGFloat
    @Environment(\.psycheReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @State private var impulses: [TempleImpulse] = []
    @State private var particleBottom: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { proxy in
                HomeTempleField.surfaceHeight(for: proxy.size.width, topInset: topInset)
            } action: { particleBottom = $0 }
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                guard visible, !reduceMotion, phase == .active, tap.location.y <= particleBottom else { return }
                let now = CACurrentMediaTime()
                let impulse = TempleImpulse(origin: tap.location, start: now, seed: .random(in: 0..<1))
                impulses = Array(impulses.filter { $0.isLive(at: now) }.suffix(7)) + [impulse]
            })
            .backgroundPreferenceValue(HomeTempleStarBounds.self) { strip in
                if visible {
                    GeometryReader { proxy in
                        TempleParticleSurface(
                            topInset: topInset,
                            blurStart: strip.map { proxy[$0].maxY } ?? (topInset + Self.headroom + 108),
                            dark: scheme == .dark,
                            impulses: impulses
                        )
                        .frame(width: proxy.size.width,
                               height: HomeTempleField.surfaceHeight(for: proxy.size.width, topInset: topInset))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: visible) { value in if !value { impulses = [] } }
            .onChange(of: reduceMotion) { value in if value { impulses = [] } }
            .onChange(of: phase) { value in if value != .active { impulses = [] } }
            .onDisappear { impulses = [] }
    }
}

private struct TempleImpulse: Equatable {
    let origin: CGPoint
    let start: CFTimeInterval
    let seed: Float

    // One outward kick per point, followed by a non-oscillating return.
    func progress(at now: CFTimeInterval) -> Float { Float(max(0, now - start) / 0.84) }
    func isLive(at now: CFTimeInterval) -> Bool { progress(at: now) < 1 }
}

private struct TempleParticleSurface: UIViewRepresentable, Equatable {
    let topInset: CGFloat
    let blurStart: CGFloat
    let dark: Bool
    let impulses: [TempleImpulse]

    func makeUIView(context: Context) -> TempleParticleView {
        let view = TempleParticleView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.prepare(vertex: "psycheTempleParticles")
        return view
    }

    func updateUIView(_ view: TempleParticleView, context: Context) {
        view.update(self)
    }

    static func dismantleUIView(_ view: TempleParticleView, coordinator: ()) {
        view.isPaused = true
    }
}

/// Shared point-sprite path for the launch butterfly and the home temple.
/// Only a small uniform buffer changes per frame. Pipeline creation does not
/// hold up the first interactive home frame.
class PsychePointSurface: MTKView {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?

    func prepare(vertex: String) {
        isOpaque = false
        backgroundColor = .clear
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        isUserInteractionEnabled = false
        isPaused = true
        enableSetNeedsDisplay = true
        guard let device, let library = Self.galleryLibrary(device),
              let vertexFunction = library.makeFunction(name: vertex),
              let fragmentFunction = library.makeFunction(name: "psycheTempleDot") else { return }
        queue = device.makeCommandQueue()
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.inputPrimitiveTopology = .point
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = colorPixelFormat
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        device.makeRenderPipelineState(descriptor: descriptor) { [weak self] state, _ in
            guard let state else { return }
            DispatchQueue.main.async {
                self?.pipeline = state
                self?.refreshDrawing()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window { preferredFramesPerSecond = window.screen.maximumFramesPerSecond }
        refreshDrawing()
    }

    var animatingPoints: Bool { false }

    func refreshDrawing() {
        let active = window != nil && pipeline != nil && animatingPoints
        if enableSetNeedsDisplay == active { enableSetNeedsDisplay = !active }
        if isPaused == active { isPaused = !active }
        if !active, window != nil, pipeline != nil { setNeedsDisplay() }
    }

    @discardableResult
    func drawPoints(_ vertices: MTLBuffer, count: Int, frame: UnsafeRawBufferPointer) -> Bool {
        guard let pipeline, let base = frame.baseAddress, count > 0,
              let command = queue?.makeCommandBuffer(),
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setVertexBytes(base, length: frame.count, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
        return true
    }
}

private final class TempleParticleView: PsychePointSurface {
    private var surface: TempleParticleSurface?
    private var vertices: MTLBuffer?
    private var count = 0
    private var plateWidth: CGFloat = 0
    private var lastDrawableSize: CGSize = .zero

    override var animatingPoints: Bool {
        surface?.impulses.last?.isLive(at: CACurrentMediaTime()) == true
    }

    func update(_ next: TempleParticleSurface) {
        guard surface != next else { return }
        if surface?.topInset != next.topInset { plateWidth = 0 }
        surface = next
        refreshDrawing()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard drawableSize != lastDrawableSize else { return }
        lastDrawableSize = drawableSize
        if isPaused { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        let now = CACurrentMediaTime()
        guard let surface, let device else { return }
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if plateWidth != size.width {
            let points = HomeTempleField.points(width: size.width, topInset: surface.topInset)
            count = points.count
            vertices = points.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
            }
            plateWidth = size.width
        }
        guard let vertices else { return }

        let ink = surface.dark ? SIMD3<Float>(1, 0.83, 0.41) : SIMD3<Float>(0.76, 0.54, 0.09)
        var frameData = [
            SIMD4<Float>(Float(size.width), Float(size.height),
                         Float(drawableSize.width / size.width), Float(surface.blurStart)),
            SIMD4<Float>(ink, 0)
        ]
        for tap in surface.impulses where tap.isLive(at: now) {
            frameData.append(SIMD4<Float>(Float(tap.origin.x), Float(tap.origin.y),
                                          tap.progress(at: now), tap.seed))
        }
        let liveCount = frameData.count - 2
        frameData[1].w = Float(liveCount)
        frameData.withUnsafeBytes { bytes in
            _ = drawPoints(vertices, count: count, frame: bytes)
        }
        if liveCount == 0, !isPaused { refreshDrawing() }
    }
}

private enum HomeTempleField {
    // A single scale preserves the elevation's proportions. The end columns
    // stay in frame, while the bottom steps run beyond the edges of a phone.
    static func scale(for width: CGFloat) -> CGFloat { min(width / 312, 1.65) }

    // No dependency on viewport height. Editing and keyboard avoidance must
    // never rescale the façade or recreate the Metal drawable.
    static func surfaceHeight(for width: CGFloat, topInset: CGFloat) -> CGFloat {
        ceil(topInset + 188 * scale(for: width) + 24)
    }

    static func points(width: CGFloat, topInset: CGFloat) -> [SIMD4<Float>] {
        let scale = scale(for: width)
        let step = max(2.14, 1.77 * scale)
        let rows = Int(ceil(188 * scale / step))
        let columns = Int(ceil(170 * scale / step))
        var points: [SIMD4<Float>] = []
        points.reserveCapacity(rows * columns)
        for row in 0...rows {
            let y = CGFloat(row) * step
            for column in -columns...columns {
                let x = CGFloat(column) * step
                let u = abs(x / scale)
                // The horizontal courses rise slightly at the center.
                let v = y / scale - 1.15 * (u / 155) * (u / 155)
                let weight = elevation(u, v)
                var seed = (row + 1) * 104729 + (column + columns + 1) * 7919
                func random() -> CGFloat {
                    seed = seed * 16807 % 2147483647
                    return CGFloat(seed - 1) / 2147483646
                }
                let alpha: CGFloat
                if weight > 0.04, random() < 0.54 + weight * 0.74 {
                    alpha = weight * (0.68 + 0.32 * random())
                } else if random() < 0.039 * (1 - fade(144, 170, u)) {
                    alpha = 0.08 + 0.15 * random()
                } else {
                    continue
                }
                let jitter: CGFloat = weight > 0.04 ? 0.34 : 2.1
                let px = width / 2 + x + (random() - 0.5) * jitter
                let py = topInset + y + (random() - 0.5) * jitter
                let radius = (0.35 + 0.47 * sqrt(weight) + 0.13 * random()) * step / 2.28
                points.append(SIMD4<Float>(Float(px), Float(py), Float(radius), Float(alpha)))
            }
        }
        return points
    }

    private static func fade(_ a: CGFloat, _ b: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, (value - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func near(_ value: CGFloat, _ target: CGFloat, _ width: CGFloat) -> CGFloat {
        1 - fade(0, width, abs(value - target))
    }

    // Mirror four axes to form the Parthenon's eight-column Doric front.
    // The narrower outer bay aligns the last triglyph with the corner.
    private static func columnAxis(_ x: CGFloat) -> CGFloat {
        if x < 42.2 { return 21.1 }
        if x < 84.4 { return 63.3 }
        if x < 125.0 { return 105.5 }
        return 144.5
    }

    private static func elevation(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        if y < 38.5 {
            let pitch = y - 5.5 - x * 0.194
            guard x < 157, pitch > -2.1 else { return 0 }
            let cornice = max(0.95 * near(pitch, 0, 2.2), 0.65 * near(pitch, 4.3, 1.9))
            let ledge = 0.53 * near(y, 36.6, 1.9)
            // Broken silhouettes in the shallow, recessed tympanum.
            let relief = 0.15 + 0.20 * near(y, 27 + 3.3 * sin(x * 0.21), 8)
            let grain = 0.07 * cos(x * 0.38 + y * 0.13)
            return max(cornice, ledge, (relief + grain) * fade(4, 9, pitch))
        }
        if y < 68 {
            guard x < 157 else { return 0 }
            if y < 45 {
                return max(0.18, 0.91 * near(y, 40, 2.45), 0.63 * near(y, 44, 1.9))
            }
            guard x < 153 else { return 0 }
            if y < 56.5 {
                // Grooved triglyphs alternate with quieter metopes.
                let phase = x < 116 ? x / 21.1 : (x - 105.5) / 21.9
                let d = abs(phase - phase.rounded()) * 21.1
                if d < 4.9 { return 0.39 + 0.30 * near(d, 3.4, 1.7) + 0.29 * near(d, 0, 1.5) }
                return 0.13 + 0.13 * near(y, 51.5, 4.5)
            }
            return max(0.17, 0.77 * near(y, 57.6, 2.1), 0.68 * near(y, 65.5, 2.5))
        }
        if y < 168 {
            let progress = max(0, (y - 78) / 90)
            let axis = columnAxis(x)
            let dx = x - axis + (1 - progress) * 0.8
            let d = abs(dx)
            if y < 77.5 {
                // Square abacus, sloped echinus and a narrow ring at the neck.
                if y < 71.4, d <= 12.4 { return 0.82 }
                if y < 75.4, d < 11.9 - (y - 71.4) * 0.96 { return 0.62 }
                return d < 8.5 ? 0.81 : 0
            }
            let radius = 7.35 + 2.1 * progress + 0.4 * sin(.pi * progress)
            if d < radius + 0.9 {
                let flutes = 0.14 * cos(dx * 1.46)
                let light = 0.39 - 0.10 * dx / radius
                let edge = 0.79 * near(d, radius - 0.45, 1.85)
                return max(edge, (light + flutes) * (1 - fade(radius - 1, radius + 0.9, d)))
            }
            // The inner wall is intentionally much darker than the colonnade.
            if x > 12, x < 114 { return 0.062 + 0.08 * near(x, 15, 2.4) }
            return 0
        }
        if y < 184, x < 155 + 0.72 * (y - 168) {
            return max(0.66 * near(y, 169, 2.4), 0.54 * near(y, 175, 2.25), 0.40 * near(y, 181, 2.2))
        }
        return 0
    }
}

private extension PsychePointSurface {
    static func galleryLibrary(_ device: MTLDevice) -> MTLLibrary? {
        if let library = cachedLibrary { return library }
        let library = try? device.makeLibrary(source: Self.shader, options: nil)
        cachedLibrary = library
        return library
    }
    static var cachedLibrary: MTLLibrary?
    static let shader = #"""
#include <metal_stdlib>
using namespace metal;

struct TempleDot {
    float4 position [[position]];
    float diameter [[point_size]];
    float4 ink;
    float3 profile; // radius, Gaussian standard deviation, half extent in points
};

vertex TempleDot psycheTempleParticles(uint index [[vertex_id]],
                                       device const float4 *points [[buffer(0)]],
                                       constant float4 *frame [[buffer(1)]]) {
    const float4 viewport = frame[0];
    const float4 tint = frame[1];
    const float4 particle = points[index];
    float2 offset = 0.0f;
    // Tap nearby points simultaneously. Distance only attenuates momentum,
    // so no travelling wave or moving light crosses the façade.
    const float reach = clamp(viewport.x * 0.16f, 54.0f, 74.0f);
    for (uint i = 0; i < uint(tint.w); ++i) {
        float4 tap = frame[2 + i];
        float2 delta = particle.xy - tap.xy;
        float d2 = dot(delta, delta);
        if (d2 >= reach * reach) continue;
        float distance = sqrt(d2);
        // Stable per-point scatter gives each dot its own direction and speed.
        // Every tap starts from the rest position, so taps can overlap.
        float3 seed = fract(float3(particle.xy, float(index)) * float3(0.1031f, 0.1137f, 0.1379f) + tap.w);
        seed += dot(seed, seed.yzx + 19.19f);
        float3 random = fract((seed.xxy + seed.yzz) * seed.zyx);
        float2 radial = delta / max(distance, 0.1f);
        float2 drift = 2.0f * random.xy - 1.0f;
        float2 velocity = radial * (8.0f + 10.0f * random.z) + drift * 3.8f;
        float falloff = 1.0f - distance / reach;
        float age = tap.z * (6.4f + 4.8f * random.x);
        float motion = age * exp(1.0f - age) * (1.0f - smoothstep(0.62f, 1.0f, tap.z));
        offset += velocity * (falloff * falloff * motion);
    }
    // Soft saturation avoids piling rapid taps against a hard circular edge.
    offset *= rsqrt(1.0f + dot(offset, offset) / (24.0f * 24.0f));
    float2 pos = particle.xy + offset;
    float blur = smoothstep(viewport.w, viewport.w + 62.0f, particle.y);
    float radius = particle.z;
    float sigma = blur * 4.25f;
    float extent = radius + 1.0f / viewport.z + sigma * 2.75f;
    float opacity = particle.w * (tint.x > 0.9f ? 0.76f : 0.65f)
                  * (1.0f - 0.68f * blur);
    TempleDot out;
    out.position = float4(pos / viewport.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    out.diameter = extent * 2.0f * viewport.z;
    out.ink = float4(tint.xyz, opacity);
    out.profile = float3(radius, sigma, extent);
    return out;
}

// Both fields use point sprites in the same premultiplied-alpha pipeline.
// Each butterfly record contains the original artwork dot and a seeded
// outward trajectory. There is no constant screen-space drift.
vertex TempleDot psycheLaunchParticles(uint index [[vertex_id]],
                                       device const float4 *points [[buffer(0)]],
                                       constant float4 *frame [[buffer(1)]]) {
    float4 viewport = frame[0];
    float4 point = points[2 * index];
    float4 flight = points[2 * index + 1];
    float t = viewport.w;
    float k = smoothstep(0.095f + flight.z * 0.21f, 0.85f + flight.z * 0.15f, t);
    float2 xy = point.xy + flight.xy * k;
    float glint = (1.0f - smoothstep(0.0f, 0.16f, abs(length(point.xy) / 82.0f - 2.1f * t)))
                * smoothstep(0.0f, 0.075f, t);
    float radius = point.z * (1.0f + glint * 0.25f) * (1.0f - 0.36f * k);
    float extent = radius + 1.0f / viewport.z;
    float3 base = flight.w > 0.72f ? frame[2].rgb : frame[1].rgb;
    TempleDot out;
    out.position = float4(xy / viewport.xy * float2(2.0f, -2.0f), 0.0f, 1.0f);
    out.diameter = 2.0f * extent * viewport.z;
    out.ink = float4(mix(base, frame[3].rgb, glint),
                     point.w * (1.0f - smoothstep(0.05f, 0.98f, k)));
    out.profile = float3(radius, 0.0f, extent);
    return out;
}

fragment half4 psycheTempleDot(TempleDot in [[stage_in]], float2 uv [[point_coord]]) {
    float radius = in.profile.x;
    float sigma = in.profile.y;
    float d = length((uv - 0.5f) * 2.0f * in.profile.z);
    float aa = max(fwidth(d) * 0.55f, 0.12f);
    float crisp = 1.0f - smoothstep(radius - aa, radius + aa, d);
    if (sigma <= 0.001f) {
        float alpha = saturate(in.ink.a * crisp);
        return half4(half3(in.ink.rgb * alpha), half(alpha));
    }
    // Broaden each dot's footprint while preserving its integrated intensity.
    // Only the background blurs, so list text and avatars always stay sharp.
    float variance = radius * radius * 0.5f + sigma * sigma;
    float gaussian = 0.5f * radius * radius / variance * exp(-0.5f * d * d / variance);
    float a = saturate(in.ink.a * mix(crisp, gaussian, smoothstep(0.0f, 1.2f, sigma)));
    return half4(half3(in.ink.rgb * a), half(a));
}
"""#
}
