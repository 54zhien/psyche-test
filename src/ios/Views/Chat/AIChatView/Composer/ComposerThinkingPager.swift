import SwiftUI
import UIKit

/// Drag samples only invalidate the panel transform and the accessory fades.
/// Neither the editor's layout nor the glass surface observes this object.
@MainActor
private final class PageTravel: ObservableObject {
    @Published var progress: CGFloat = 0
}

@MainActor
final class ComposerThinkingMode: ObservableObject {
    struct Panel {
        let levels: [ThinkingLevel]
        let initial: ThinkingLevel
        let draft: String
        let editorHeight: CGFloat
        let editorWidth: CGFloat
    }

    private enum Route { case editor, opening, closing, controls }
    private var route: Route?
    private var completion: Task<Void, Never>?
    private var travel: CGFloat = 1
    private var expansionEnd: CFTimeInterval = 0
    let space = UUID()
    var bounds: CGRect = .zero
    fileprivate let slide = PageTravel()
    private weak var editor: PastableUITextView?
    @Published private(set) var panel: Panel?
    @Published private(set) var expanded = false
    @Published private(set) var moving = false
    @Published private(set) var isOpen = false
    var coversEditor: Bool { isOpen || moving || route == .opening }

    func attachEditor(_ view: PastableUITextView) {
        guard editor !== view else { return }
        editor = view
        view.setThinkingProgress(slide.progress)
    }

    private func prepare(_ vm: AIChatViewModel) -> Bool {
        guard !vm.isHelper, vm.activeBotId != nil || vm.activeBotProfile != nil,
              let entry = vm.resolveCurrentEntry() else { return false }
        let levels = entry.selectableThinkingLevels
        guard !levels.isEmpty else { return false }
        if panel == nil {
            panel = Panel(levels: levels, initial: vm.currentThinkingLevel, draft: vm.inputText,
                          editorHeight: bounds.height, editorWidth: bounds.width)
        }
        return true
    }

    private func start() {
        completion?.cancel()
        completion = nil
        moving = true
        travel = min(300, max(135, bounds.width * 0.76))
    }

    private func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        let reduced = UIAccessibility.isReduceMotionEnabled
        let duration: Double = reduced ? 0.12 : (value ? 0.24 : 0.21)
        expansionEnd = CACurrentMediaTime() + duration
        // One native resize per transition. Re-measuring the live text view
        // (and retargeting the chat viewport) at every finger sample stutters.
        withAnimation(.timingCurve(0.2, 0.74, 0.24, 1, duration: duration)) {
            expanded = value
        }
    }

    func change(_ value: DragGesture.Value, permitted: Bool, vm: AIChatViewModel) -> Bool {
        let delta = value.translation
        if route == nil {
            let horizontal = abs(delta.width) > abs(delta.height) * 1.35
            let startPoint = value.startLocation
            if moving {
                route = .controls
            } else if isOpen {
                // Never take the rail's own horizontal gesture. Only the
                // title strip can return to the keyboard by swiping.
                let headerBottom = bounds.midY - BotThinkingControl.panelHeight / 2 + BotThinkingControl.headerHeight
                if horizontal, delta.width > 0, bounds.contains(startPoint), startPoint.y < headerBottom {
                    route = .closing
                    start()
                } else {
                    route = .controls
                }
            } else if horizontal, delta.width < 0, permitted, bounds.contains(startPoint), prepare(vm) {
                route = .opening
                start()
            } else {
                route = horizontal ? .controls : .editor
            }
        }
        switch route {
        case .opening, .closing:
            let dx = isOpen ? delta.width : -delta.width
            let fraction = min(1, max(0, dx - 12) / travel)
            if !isOpen && fraction > 0.035 { setExpanded(true) }
            let next = isOpen ? 1 - fraction : fraction
            if next != slide.progress {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { slide.progress = next }
                editor?.setThinkingProgress(next)
            }
            return true
        case .controls: return true
        case .editor, nil: return false
        }
    }

    func finish(_ value: DragGesture.Value) -> Bool {
        let locked = route
        route = nil
        guard locked == .opening || locked == .closing else { return locked == .controls || isOpen }
        let sign: CGFloat = isOpen ? 1 : -1
        let dx = sign * value.translation.width
        let projected = sign * value.predictedEndTranslation.width
        let commit = dx > travel * 0.34 || (dx > 30 && projected > travel * 0.58)
        settle(open: commit ? !isOpen : isOpen)
        return true
    }

    func cancelPan() {
        guard let cancelled = route else { return }
        route = nil
        if cancelled == .opening || cancelled == .closing { settle(open: isOpen) }
    }

    func open(_ vm: AIChatViewModel) {
        guard !isOpen, !moving, prepare(vm) else { return }
        start()
        settle(open: true)
    }

    func close() {
        guard isOpen || route == .opening else { return }
        if route != nil { route = .controls }
        settle(open: false)
    }

    func reset() {
        completion?.cancel()
        completion = nil
        route = nil
        expansionEnd = 0
        if expanded { expanded = false }
        if moving { moving = false }
        if isOpen { isOpen = false }
        if slide.progress != 0 { slide.progress = 0 }
        editor?.setThinkingProgress(0)
        if panel != nil { panel = nil }
    }

    private func settle(open: Bool) {
        completion?.cancel()
        if !moving { moving = true }
        isOpen = open
        setExpanded(open)
        let destination: CGFloat = open ? 1 : 0
        let remaining = Double(abs(destination - slide.progress))
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.105 + 0.16 * remaining
        withAnimation(.timingCurve(0.18, 0.78, 0.24, 1, duration: duration)) {
            slide.progress = destination
        }
        editor?.setThinkingProgress(destination, duration: duration)
        // Keep one still rail in the transition. Resume the particle clock
        // only once the longer of the horizontal and vertical motions ends.
        let delay = max(duration, expansionEnd - CACurrentMediaTime())
        completion = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.moving = false
            if !self.isOpen { self.panel = nil }
            self.completion = nil
        }
    }
}

/// Keep the real editor mounted at its original proposal, including any
/// marked text and keyboard focus. Horizontal movement never changes layout.
private struct ThinkingPageLayout: Layout {
    var expansion: CGFloat
    let panel: ComposerThinkingMode.Panel?
    let panelHeight: CGFloat

    var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let editor = subviews.first else { return .zero }
        let size: CGSize
        if let panel, panel.editorHeight > 0, let width = proposal.width,
           abs(panel.editorWidth - width) < 0.5 {
            size = CGSize(width: width, height: panel.editorHeight)
        } else {
            size = editor.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        }
        return CGSize(width: size.width, height: size.height + (panelHeight - size.height) * min(1, max(0, expansion)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                               proposal: ProposedViewSize(width: bounds.width, height: nil))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: bounds.width, height: panelHeight))
        }
    }
}

private struct PageTranslation: GeometryEffect {
    var offset: CGFloat
    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: size.width * offset, y: 0))
    }
}

private struct ThinkingSlide: ViewModifier {
    @ObservedObject var slide: PageTravel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(PageTranslation(offset: reduceMotion ? 0 : (1 - slide.progress) * 0.55))
            .opacity(slide.progress)
    }
}

/// iOS 26 also has a *content* back swipe. Its recognizer lives above
/// SwiftUI and can begin a navigation transition (and dismiss the keyboard)
/// before the composer DragGesture knows this is a horizontal pan. Give only
/// pans inside this row priority. Leave the system screen-edge swipe alone.
@available(iOS 26.0, *)
private struct ComposerSwipeBoundary: UIViewRepresentable {
    func makeUIView(context: Context) -> Boundary { Boundary() }
    func updateUIView(_ view: Boundary, context: Context) { view.connect() }
    static func dismantleUIView(_ view: Boundary, coordinator: ()) { view.disconnect() }

    final class Boundary: UIView, UIGestureRecognizerDelegate {
        private weak var backSwipe: UIGestureRecognizer?
        private let pan = UIPanGestureRecognizer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            connect()
        }

        func connect() {
            guard window != nil, let nav = chatInputBarNearestViewController?.navigationController,
                  let pop = nav.interactiveContentPopGestureRecognizer, let host = pop.view
            else { disconnect(); return }
            guard backSwipe !== pop || pan.view !== host else { return }
            disconnect()
            backSwipe = pop
            host.addGestureRecognizer(pan)
        }

        func disconnect() {
            pan.view?.removeGestureRecognizer(pan)
            backSwipe = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, touch.window === window, bounds.contains(touch.location(in: self)),
                  let nav = chatInputBarNearestViewController?.navigationController,
                  let page = nav.topViewController?.viewIfLoaded, isDescendant(of: page) else { return false }
            let x = touch.location(in: window).x
            return effectiveUserInterfaceLayoutDirection == .rightToLeft ? x < window.bounds.maxX - 24 : x > 24
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: self)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other === backSwipe
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other !== backSwipe
        }
    }
}

@MainActor
struct ComposerThinkingPager: ViewModifier {
    @ObservedObject var mode: ComposerThinkingMode
    let vm: AIChatViewModel
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let panelHeight = BotThinkingControl.panelHeight
        ThinkingPageLayout(expansion: mode.expanded ? 1 : 0, panel: mode.panel, panelHeight: panelHeight) {
            // Never make the SwiftUI subtree hosting the first responder
            // transparent, even via a mask. The panel intercepts its touches.
            content.accessibilityHidden(mode.coversEditor)
            if let panel = mode.panel {
                ThinkingPanel(panel: panel, vm: vm, paused: mode.moving, close: mode.close)
                    .frame(height: panelHeight)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .background { Color.clear.contentShape(Rectangle()).onTapGesture {} }
                    .contentShape(Rectangle())
                    .transition(.identity)
                    .modifier(ThinkingSlide(slide: mode.slide))
                    .allowsHitTesting(mode.isOpen)
                    .accessibilityHidden(!mode.isOpen)
                    .accessibilityAction(.escape, mode.close)
            }
        }
        .clipped()
        .background {
            if #available(iOS 26, *) { ComposerSwipeBoundary() }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(mode.space)) } action: {
            mode.bounds = $0
        }
        // Move first-use font outlines and marble decoding out of the swipe.
        // Warm the current face first, then spread the remaining small atlas
        // over idle intervals instead of rendering it under the finger.
        .task(id: vm.selectedModel.id) { @MainActor in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard mode.panel == nil, !vm.isHelper, vm.activeBotId != nil || vm.activeBotProfile != nil,
                  let levels = vm.resolveCurrentEntry()?.selectableThinkingLevels.filter(\.isEnabled),
                  !levels.isEmpty else { return }
            ThinkingGoldStream.prepareArtwork()
            let index = levels.firstIndex(of: vm.currentThinkingLevel) ?? 0
            let rank = levels.count == 1 ? 1 : CGFloat(index) / CGFloat(levels.count - 1)
            ThinkingGoldStone.prepareArtwork(rank: rank, dark: scheme == .dark)
            await ThinkingGoldStone.warmFrames(dark: scheme == .dark) { mode.panel == nil }
        }
        .onChange(of: vm.sessionId) { _ in mode.reset() }
        .onChange(of: vm.activeBotId) { _ in mode.reset() }
        .onChange(of: vm.selectedModel.id) { _ in mode.reset() }
        .onDisappear { mode.reset() }
    }

    private struct ThinkingPanel: View {
        let panel: ComposerThinkingMode.Panel
        let vm: AIChatViewModel
        let paused: Bool
        let close: () -> Void
        @State private var level: ThinkingLevel?

        init(panel: ComposerThinkingMode.Panel, vm: AIChatViewModel, paused: Bool, close: @escaping () -> Void) {
            self.paused = paused
            self.panel = panel
            self.vm = vm
            self.close = close
            _level = State(initialValue: panel.initial)
        }

        var body: some View {
            BotThinkingControl(levels: panel.levels, selection: Binding(
                get: { level },
                set: { next in
                    guard let next, level != next else { return }
                    level = next
                    vm.setThinkingLevel(next, interactive: true)
                }
            ), returnToEditor: close, paused: paused)
            .onDisappear { ProviderConfigStore.shared.flushInteractiveEffort() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                ProviderConfigStore.shared.flushInteractiveEffort()
            }
        }
    }
}

/// Fade only non-editing controls and suggestion popovers.
struct ComposerThinkingVisibility: ViewModifier {
    @ObservedObject private var slide: PageTravel
    @ObservedObject private var mode: ComposerThinkingMode

    init(mode: ComposerThinkingMode) {
        self.mode = mode
        self.slide = mode.slide
    }

    func body(content: Content) -> some View {
        content
            .opacity(max(0, 1 - 3 * slide.progress))
            .allowsHitTesting(!mode.coversEditor)
            .accessibilityHidden(mode.coversEditor)
    }
}
