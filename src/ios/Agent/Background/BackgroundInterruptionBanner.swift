import Combine
import SwiftUI

private enum InterruptionSurface {
    static func glass(tint: Color? = nil, fallback: Color? = nil) -> some ViewModifier {
        PsycheFloatingGlassSurface(
            shape: RoundedRectangle(
                cornerRadius: PsycheRadius.concentric(inner: PsycheRadius.surface, padding: PsycheSpacing.smPlus),
                style: .continuous
            ),
            interactive: false,
            tint: tint ?? PsycheColors.bgElevatedPrimary.opacity(0.72),
            opaqueFallback: fallback ?? PsycheColors.bgElevatedPrimary
        )
    }
}

/// A recovery notice owns its background suggestion, giving a single
/// surface with independent recovery and settings actions.
struct ConversationNoticeGlass: ViewModifier {
    var tint: Color? = nil
    var opaqueFallback: Color? = nil

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            BackgroundInterruptionBanner(embedded: true)
        }
        .modifier(InterruptionSurface.glass(tint: tint, fallback: opaqueFallback))
    }
}

struct BackgroundInterruptionBanner: View {
    var embedded = false
    @ObservedObject private var tracker = BackgroundInterruptionTracker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            if tracker.showBanner {
                if embedded {
                    PsycheRule().padding(.horizontal, PsycheSpacing.lg)
                    actions
                        .padding(.horizontal, PsycheSpacing.md)
                        .padding(.bottom, PsycheSpacing.xs)
                } else {
                    VStack(spacing: PsycheSpacing.xsPlus) {
                        HStack(spacing: PsycheSpacing.smPlus) {
                            PsycheIconView(.warning, size: PsycheIconMetrics.menu)
                                .foregroundStyle(PsycheColors.statusWarningText)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                Text(tracker.reason == .ranSlowly
                                     ? AppLocalized("Background Task Ran Slowly")
                                     : AppLocalized("Background Task Interrupted"))
                                    .font(PsycheTypography.labelLarge)
                                Text(explanation)
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .font(PsycheTypography.sectionHeader)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.horizontal, PsycheSpacing.xsPlus)
                        actions
                    }
                    .foregroundStyle(PsycheColors.textPrimary)
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.mdPlus)
                    .padding(.bottom, PsycheSpacing.xsPlus)
                    .modifier(InterruptionSurface.glass())
                    .offset(y: min(dragOffset, 0))
                    .gesture(swipeToDismiss)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: tracker.showBanner)
        // Keep the settings presenter alive after the suggestion is dismissed.
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                EnhancedBackgroundSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            PsycheIconButton(icon: .close, label: Text("Close"), emphasis: .plain) {
                                showSettings = false
                            }
                        }
                    }
            }
            .appFontScale()
            .psycheEditorPresentation()
        }
    }

    private var explanation: String {
        tracker.reason == .ranSlowly
            ? AppLocalized("Turn on Enhanced Background for better background performance")
            : AppLocalized("Enable enhanced background to keep tasks running")
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PsycheSpacing.sm) {
                embeddedTitle
                Spacer(minLength: 0)
                actionButtons
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                embeddedTitle
                HStack(spacing: PsycheSpacing.sm) {
                    actionButtons
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        // The master alone can be on while Background Speak is still off.
        .onReceive(BackgroundKeepAliveManager.shared.$enhancedBackgroundEnabled
            .combineLatest(BackgroundKeepAliveManager.shared.$backgroundSpeakEnabled)) { enhanced, speech in
            if enhanced && speech { tracker.dismiss() }
        }
    }

    @ViewBuilder private var embeddedTitle: some View {
        if embedded {
            Text("Enhanced Background Execution")
                .foregroundStyle(PsycheColors.textSecondary)
                .font(PsycheTypography.labelMedium)
                .padding(.leading, PsycheSpacing.xs)
                .accessibilityHint(Text(explanation))
        }
    }

    @ViewBuilder private var actionButtons: some View {
        Button {
            tracker.remindLaterAndDismiss()
        } label: {
            Text("Remind me later")
                .font(PsycheTypography.sectionHeader)
                .foregroundStyle(PsycheColors.textSecondary)
                .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        PsycheIconButton(icon: .settings, label: Text("Settings"), emphasis: .plain, feedback: .panel) {
            DeepLinkCoordinator.shared.setFocus(rawQueryValue: BackgroundInterruptionTracker.enableFocusQuery)
            showSettings = true
            tracker.dismiss()
        }
        Button {
            PsycheHaptics.play(.panel)
            let keepAlive = BackgroundKeepAliveManager.shared
            if !keepAlive.enhancedBackgroundEnabled { keepAlive.enhancedBackgroundEnabled = true }
            if !keepAlive.backgroundSpeakEnabled { keepAlive.backgroundSpeakEnabled = true }
            tracker.dismiss()
        } label: {
            Text("Enable")
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.glassButtonLabel)
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.compact)
                .background(PsycheColors.glassButtonGold, in: Capsule())
                .frame(minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .layoutPriority(1)
    }

    private var swipeToDismiss: some Gesture {
        DragGesture(minimumDistance: PsycheSpacing.md)
            .onChanged { value in dragOffset = value.translation.height }
            .onEnded { value in
                if value.translation.height < -40 { tracker.dismiss() }
                withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                    dragOffset = 0
                }
            }
    }
}
