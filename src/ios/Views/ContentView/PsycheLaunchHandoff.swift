import SwiftUI
import UIKit
import MetalKit

/// The first home frame starts the handoff. Bot, room and history loading never gate it.
@MainActor
struct PsycheLaunchHandoff: View {
    let isHome: Bool
    private static var didPresent = false
    private static let duration: TimeInterval = 0.48
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var eligible = !PsycheLaunchHandoff.didPresent
    @State private var startedAt: CFTimeInterval?

    private var canShow: Bool { eligible && isHome && !reduceMotion }

    var body: some View {
        ZStack {
            if canShow {
                ZStack {
                    Color("PsycheLaunchBackground")
                    PsycheImageResources.artwork("PsycheLaunchHalo", dark: scheme == .dark)
                        .resizable().frame(width: 280, height: 264)
                }
                .opacity(startedAt == nil ? 1 : 0)
                .animation(.easeInOut(duration: Self.duration * 0.66).delay(Self.duration * 0.34),
                           value: startedAt != nil)

                LaunchButterfly(start: startedAt, duration: Self.duration)
                    .frame(width: 460, height: 460)
                    .opacity(startedAt == nil ? 1 : 0)
                    .animation(.easeOut(duration: Self.duration * 0.33).delay(Self.duration * 0.67),
                               value: startedAt != nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: canShow) {
            guard eligible else { return }
            let firstAppearance = !Self.didPresent
            Self.didPresent = true
            guard firstAppearance, canShow, scene != .background,
                  !SessionLockStore.shared.appIsLocked else {
                eligible = false
                return
            }
            CrashBreadcrumbs.record("launch.fade", detail: "begin")
            startedAt = CACurrentMediaTime()
            // The first frame is already interactive, even if Metal is unavailable.
            try? await Task.sleep(for: .seconds(Self.duration))
            eligible = false
            CrashBreadcrumbs.record("launch.hide", detail: "end")
        }
        .onChange(of: scene) { phase in
            if phase != .active && eligible { eligible = false }
        }
    }
}

/// The launch still and animated points share the same 136 × 112 pt origin.
private struct LaunchButterfly: UIViewRepresentable {
    let start: CFTimeInterval?
    let duration: TimeInterval

    func makeUIView(context: Context) -> ButterflySurface {
        let view = ButterflySurface(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.prepare(vertex: "psycheLaunchParticles")
        view.loadArtwork(dark: context.environment.colorScheme == .dark)
        return view
    }

    func updateUIView(_ view: ButterflySurface, context: Context) {
        view.begin(at: start, duration: duration)
    }

    static func dismantleUIView(_ view: ButterflySurface, coordinator: ()) {
        view.isPaused = true
    }
}

private final class ButterflySurface: PsychePointSurface {
    private let still = UIImageView()
    private var start: CFTimeInterval?
    private var duration: TimeInterval = 0
    private var vertices: MTLBuffer?
    private var count = 0
    private var uniforms = [SIMD4<Float>](repeating: .zero, count: 4)

    override var animatingPoints: Bool { start != nil && vertices != nil }

    func loadArtwork(dark: Bool) {
        still.image = PsycheImageResources.uiImage("PsycheLaunchButterfly", dark: dark)
        still.contentMode = .scaleAspectFit
        addSubview(still)
        guard let device, let data = PsycheArtworkData.load("PsycheLaunchPoints"), data.count >= 9 else { return }
        // Each 9-byte record comes from the same samples as the launch PNGs.
        // Decode and seed trajectories once, outside the render loop.
        let bytes = [UInt8](data)
        count = bytes.count / 9
        var records: [SIMD4<Float>] = []
        records.reserveCapacity(2 * count)
        for i in stride(from: 0, to: count * 9, by: 9) {
            let x = Float(Int(bytes[i]) + 256 * Int(bytes[i + 1])) / 100 - 68
            let y = Float(Int(bytes[i + 2]) + 256 * Int(bytes[i + 3])) / 100 - 56
            let delay = Float(bytes[i + 6]) / 255
            let scatter = Float(bytes[i + 7]) / 255 - 0.5
            let tone = Float(bytes[i + 8]) / 255
            let angle = atan2(y, x) + scatter * 1.15
            let distance = 64 + 88 * tone
            records.append(SIMD4(x, y, Float(bytes[i + 4]) / 200, Float(bytes[i + 5]) / 255))
            records.append(SIMD4(cos(angle) * distance, sin(angle) * distance, delay, tone))
        }
        vertices = records.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        still.frame = CGRect(x: bounds.midX - 68, y: bounds.midY - 56, width: 136, height: 112)
    }

    func begin(at time: CFTimeInterval?, duration: TimeInterval) {
        guard let time, start == nil else { return }
        start = time
        self.duration = duration
        let names = ["PsycheLaunchGold", "PsycheLaunchLightGold", "PsycheLaunchFlash"]
        for (i, name) in names.enumerated() {
            let color = (UIColor(named: name) ?? PsycheUIColors.glassButtonGold).resolvedColor(with: traitCollection)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            uniforms[i + 1] = SIMD4(Float(r), Float(g), Float(b), Float(a))
        }
        refreshDrawing()
    }

    override func draw(_ rect: CGRect) {
        guard let start, let vertices, bounds.width > 0, bounds.height > 0 else { return }
        let progress = min(1, (CACurrentMediaTime() - start) / duration)
        uniforms[0] = SIMD4(Float(bounds.width), Float(bounds.height),
                            Float(drawableSize.width / bounds.width), Float(progress))
        let submitted = uniforms.withUnsafeBytes { frame in
            drawPoints(vertices, count: count, frame: frame)
        }
        if submitted, !still.isHidden { still.isHidden = true }
        if progress >= 1 { isPaused = true }
    }
}
