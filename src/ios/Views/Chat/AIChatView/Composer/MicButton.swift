//  The composer's mic button: starts voice input on touch release (finger
//  lift) so a brushing touch does not activate it.

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Mic Button (touch-release activation)

/// Mic button that triggers on touch-release (finger lift) to avoid accidental activation.
struct MicButton: View {
    @ObservedObject var speechManager: SpeechRecognitionManager
    var onTap: () -> Void
    /// Hold dictation remains provisional until release. A cancelled hold
    /// never needs to delete text that may also exist in the original draft.
    var onFinishHoldDictation: (String) -> Void
    var isVoiceActive: Bool = false
    var showsCancel: Bool = false
    /// Press feedback for the custom-gesture button.
    @State private var micPressed = false
    @State private var isHoldingDictation = false
    @State private var holdTarget: HoldTarget = .finish
    @State private var isTouchDown = false
    @State private var holdConsumedTouch = false
    @State private var holdArmTask: Task<Void, Never>? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum HoldTarget: Equatable {
        case finish
        case cancel
        case lock
    }

    private static let diameter = PsycheMetrics.Composer.buttonVisualSize
    private static let holdThresholdNs: UInt64 = 260_000_000

    private var isRecording: Bool { speechManager.state == .recording }

    var body: some View {
        // Supports both:
        // - Quick tap (release inside within <0.26s, <10pt movement): toggles inline voice mode.
        // - Press-and-hold (>=0.26s): lifts the mic button and starts live dictation;
        //   slide left to cancel, slide up to keep listening, or release to finish.
        ZStack {
            if isVoiceActive {
                Circle().fill(PsycheColors.textAccent.opacity(0.16))
                if showsCancel {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                } else {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(PsycheColors.textAccent)
                        .frame(width: 13, height: 13)
                }
            } else {
                PsycheIconView(.mic, size: PsycheIconMetrics.prominent)
                    .foregroundStyle(glyphForeground)
            }
        }
            .frame(width: Self.diameter, height: Self.diameter)
            .background {
                if isHoldingDictation {
                    Circle()
                        .fill(holdTarget == .cancel ? PsycheColors.statusErrorBg : PsycheColors.textAccent.opacity(0.18))
                } else if isRecording {
                    Circle().fill(PsycheColors.statusErrorBg)
                }
            }
            .scaleEffect(isHoldingDictation && !reduceMotion ? 1.22 : 1.0)
            .offset(y: isHoldingDictation && !reduceMotion ? -4 : 0)
            .opacity(micPressed && !isHoldingDictation ? PsycheMotion.pressedOpacity : 1)
            .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: isRecording)
            .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: isVoiceActive)
            .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isHoldingDictation)
            .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: holdTarget)
            .overlay(alignment: .topLeading) {
                if isHoldingDictation {
                    holdStatusBadge
                        .fixedSize()
                        .offset(y: -42)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .contentShape(ComposerControlHitShape())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isTouchDown {
                            isTouchDown = true
                            holdConsumedTouch = false
                            armHoldDictationIfEligible()
                        }
                        if isHoldingDictation {
                            updateHoldTarget(for: value.translation)
                        } else {
                            let moved = hypot(value.translation.width, value.translation.height)
                            if moved >= 12 {
                                holdArmTask?.cancel()
                                holdArmTask = nil
                            }
                            micPressed = Self.isInside(value.location)
                        }
                    }
                    .onEnded { value in
                        isTouchDown = false
                        holdArmTask?.cancel()
                        holdArmTask = nil
                        micPressed = false

                        if isHoldingDictation {
                            finishHoldDictation()
                            return
                        }

                        let started = Self.isInside(value.startLocation)
                        let ended = Self.isInside(value.location)
                        let moved = hypot(value.translation.width, value.translation.height)
                        guard !holdConsumedTouch, started, ended, moved < 10 else { return }
                        activate()
                    }
            )
            .onChange(of: isVoiceActive) { active in
                // Recognition can finish between touch-down on Cancel and
                // release. That touch must never start another recording.
                if !active, isTouchDown { holdConsumedTouch = true }
            }
            .onChange(of: speechManager.state) { state in
                if state == .idle && isHoldingDictation { finishHoldDictation(interrupted: true) }
            }
            .onDisappear {
                isTouchDown = false
                holdArmTask?.cancel()
                holdArmTask = nil
                if isHoldingDictation { finishHoldDictation(interrupted: true) }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate() }
            .accessibilityLabel(showsCancel ? Text("Cancel transcription")
                : (isVoiceActive || isRecording ? Text("Stop recording") : Text("Voice input")))
    }

    private var glyphForeground: Color {
        if isHoldingDictation {
            return holdTarget == .cancel ? PsycheColors.statusErrorText : PsycheColors.textAccent
        }
        return isRecording ? PsycheColors.statusErrorText : PsycheColors.iconPrimary
    }

    private var holdStatusBadge: some View {
        let label: LocalizedStringKey = switch holdTarget {
        case .cancel: "Release to cancel"
        case .lock: "Release to lock voice"
        case .finish: "Slide ← cancel · ↑ lock"
        }
        return Text(label)
            .font(PsycheTypography.labelMedium)
            .foregroundStyle(holdTarget == .cancel ? PsycheColors.statusErrorText : PsycheColors.textPrimary)
            .padding(.horizontal, PsycheSpacing.smPlus)
            .padding(.vertical, PsycheSpacing.xsPlus)
            .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
    }

    private func armHoldDictationIfEligible() {
        holdArmTask?.cancel()
        guard !isVoiceActive && !isRecording else { return }
        holdArmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.holdThresholdNs)
            guard !Task.isCancelled, isTouchDown, !isVoiceActive else { return }
            holdConsumedTouch = true
            let granted = await speechManager.requestPermissions()
            guard !Task.isCancelled, isTouchDown, granted else { return }
            do {
                try speechManager.startRecording()
                holdTarget = .finish
                isHoldingDictation = true
                PsycheHaptics.play(.hold)
            } catch {
                // Fall back silently if audio session is unavailable.
            }
        }
    }

    private func updateHoldTarget(for translation: CGSize) {
        let next: HoldTarget
        if translation.width <= -52 {
            next = .cancel
        } else if translation.height <= -48 {
            next = .lock
        } else {
            next = .finish
        }
        if next != holdTarget {
            holdTarget = next
            PsycheHaptics.play(.selection)
        }
    }

    private func finishHoldDictation(interrupted: Bool = false) {
        guard isHoldingDictation else { return }
        let target = holdTarget
        let captured = speechManager.recognizedText
        isHoldingDictation = false
        holdTarget = .finish
        speechManager.stopRecording()
        if target != .cancel, !captured.isEmpty { onFinishHoldDictation(captured) }
        guard !interrupted else { return }
        if target == .lock {
            activate(feedback: false)
        } else {
            PsycheHaptics.play(.tap)
        }
    }

    private func activate(feedback: Bool = true) {
        if feedback { PsycheHaptics.play(.selection) }
        onTap()
    }

    /// Whether a point (in the button's local space) is within the visible circle.
    private static func isInside(_ point: CGPoint) -> Bool {
        let frame = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        return ComposerControlHitShape.bounds(in: frame).contains(point)
    }
}
