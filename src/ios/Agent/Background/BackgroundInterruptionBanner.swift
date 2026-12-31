import Combine
import SwiftUI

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
        .modifier(PsycheFloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: 26, style: .continuous),
            interactive: false,
            tint: tint,
            opaqueFallback: opaqueFallback
        ))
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
                    Divider().padding(.horizontal, 16)
                    actions
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                } else {
                    VStack(spacing: 6) {
                        HStack(spacing: 10) {
                            PsycheIconView(.warning, size: 20)
                                .foregroundStyle(PsycheColors.statusWarningText)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tracker.reason == .ranSlowly
                                     ? AppLocalized("Background Task Ran Slowly")
                                     : AppLocalized("Background Task Interrupted"))
                                    .font(.subheadline.weight(.semibold))
                                Text(explanation)
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .font(.footnote)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.horizontal, 6)
                        actions
                    }
                    .foregroundStyle(PsycheColors.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                    .modifier(PsycheFloatingGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: false
                    ))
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
                            Button {
                                showSettings = false
                            } label: {
                                Label("Close", systemImage: "xmark").labelStyle(.iconOnly)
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
        HStack(spacing: 8) {
            if embedded {
                Text("Enhanced Background Execution")
                    .foregroundStyle(PsycheColors.textSecondary)
                    .font(.caption.weight(.medium))
                    .padding(.leading, 4)
                    .accessibilityHint(Text(explanation))
            }
            Spacer(minLength: 0)
            Button {
                tracker.remindLaterAndDismiss()
            } label: {
                Text("Remind me later")
                    .font(.footnote)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            Button {
                PsycheHaptics.play(.panel)
                DeepLinkCoordinator.shared.setFocus(rawQueryValue: BackgroundInterruptionTracker.enableFocusQuery)
                showSettings = true
                tracker.dismiss()
            } label: {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            Button {
                PsycheHaptics.play(.panel)
                let keepAlive = BackgroundKeepAliveManager.shared
                if !keepAlive.enhancedBackgroundEnabled { keepAlive.enhancedBackgroundEnabled = true }
                if !keepAlive.backgroundSpeakEnabled { keepAlive.backgroundSpeakEnabled = true }
                tracker.dismiss()
            } label: {
                Text("Enable")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(PsycheColors.glassButtonGold, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        // The master alone can be on while Background Speak is still off.
        .onReceive(BackgroundKeepAliveManager.shared.$enhancedBackgroundEnabled
            .combineLatest(BackgroundKeepAliveManager.shared.$backgroundSpeakEnabled)) { enhanced, speech in
            if enhanced && speech { tracker.dismiss() }
        }
    }

    private var swipeToDismiss: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in dragOffset = value.translation.height }
            .onEnded { value in
                if value.translation.height < -40 { tracker.dismiss() }
                withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                    dragOffset = 0
                }
            }
    }
}
