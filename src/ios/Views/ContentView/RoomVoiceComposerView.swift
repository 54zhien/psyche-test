import SwiftUI
import UIKit

private struct ComposerVoiceCoverKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var composerVoiceCovered: Bool {
        get { self[ComposerVoiceCoverKey.self] }
        set { self[ComposerVoiceCoverKey.self] = newValue }
    }
}

/// A short line inside the input surface. It never owns keyboard focus or
/// covers a draft. The retry actions refer to the recording on this row.
struct VoiceInputFeedback: View {
    @ObservedObject var viewModel: VoiceInputViewModel
    var draft: Binding<String>? = nil

    var body: some View {
        HStack(spacing: PsycheSpacing.sm) {
            if let failed = viewModel.retryPrompt {
                Image(systemName: "waveform.slash")
                    .accessibilityHidden(true)
                Text(AppLocalized("Transcription failed"))
                    .lineLimit(1)
                    .accessibilityHint(Text(verbatim: failed.reason))
                Spacer(minLength: 0)
                Button {
                    viewModel.retryFailedUtterance(id: failed.id, draft: draft)
                } label: {
                    Text(AppLocalized("Retry"))
                        .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.sm)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(PsycheColors.textAccent)
                .disabled(viewModel.isEditingTranscript)
                .fixedSize()
                PsycheIconButton(icon: .close, label: Text("Discard"), emphasis: .plain,
                                 side: PsycheControlHeight.sm, iconSize: PsycheIconMetrics.compact) {
                    viewModel.discardFailedUtterance(id: failed.id)
                }
            } else if let notice = viewModel.notice {
                Image(systemName: notice.symbol)
                    .accessibilityHidden(true)
                Text(verbatim: notice.message)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .task(id: notice.id) {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        viewModel.dismissNotice(id: notice.id)
                    }
            }
        }
        .buttonStyle(.plain)
        .font(PsycheTypography.bodySmall)
        .foregroundStyle(PsycheColors.textSecondary)
        .padding(.leading, PsycheSpacing.lg)
        .padding(.trailing, PsycheSpacing.sm)
        .padding(.top, PsycheSpacing.sm)
    }
}

/// Keep the original text view (including marked text, selection, and keyboard)
/// in the row. Only the field's visible contents change during dictation.
struct ComposerVoiceField: ViewModifier {
    @ObservedObject var viewModel: VoiceInputViewModel
    @ObservedObject var speechManager: SpeechRecognitionManager
    @Binding var inputText: String
    var toggleReadAloud: (() -> Void)? = nil
    var readAloudOn = false
    var emptyPlaceholder: String? = nil

    private final class LastLayout { var height: CGFloat? }
    @State private var layout = LastLayout()
    @State private var pickingModel = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let holding = speechManager.state == .recording
        let showing = holding || (viewModel.inlineActive && !viewModel.inlineEditorRevealed)
        content
            .environment(\.composerVoiceCovered, showing)
            .frame(height: showing ? layout.height : nil)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if !showing, height > 0 { layout.height = height }
            }
            .overlay(alignment: .leading) {
                if !showing, inputText.isEmpty, let emptyPlaceholder {
                    Text(verbatim: emptyPlaceholder)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textTertiary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHidden(showing)
            .overlay {
                if showing {
                    HStack(spacing: PsycheSpacing.sm) {
                        if !holding, viewModel.inlineListening { options }
                        if holding || viewModel.inlineListening {
                            DictationMeter(state: holding ? speechManager.waveformState : viewModel.waveformState)
                                .frame(maxWidth: .infinity, maxHeight: 24)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text("Listening…"))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if !holding, viewModel.inlineListening { viewModel.toggleInline(draft: $inputText) }
                                }
                        } else if viewModel.isASRStalled {
                            Button { viewModel.skipStalledTranscription() } label: {
                                Label("Use System Speech", systemImage: "forward.end.fill")
                                    .font(PsycheTypography.labelMedium)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        } else {
                            ProgressView().controlSize(.small)
                            Text(viewModel.isFinishingForSend ? AppLocalized("Transcribing, then sending…")
                                : AppLocalized("Recognizing…"))
                                .font(PsycheTypography.titleSmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, PsycheSpacing.glassRim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showing)
            .onChange(of: inputText) { value in viewModel.inlineTextChanged(value) }
            .sheet(isPresented: $pickingModel, onDismiss: { viewModel.refreshInputProvider() }) {
                NavigationStack { UnifiedModelPicker(config: .voiceInput()) }
                    .psycheEditorPresentation()
            }
    }

    private var options: some View {
        let locale = VoiceLanguages.option(for: viewModel.language)
        return Menu {
            Menu {
                ForEach(VoiceLanguages.options) { option in
                    Button {
                        viewModel.language = option.code
                    } label: {
                        if option.code == viewModel.language {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(verbatim: option.label)
                        }
                    }
                }
            } label: { Label(locale.label, systemImage: "globe") }
            Button { pickingModel = true } label: {
                Label("Choose Model", systemImage: "waveform")
            }
            if let toggleReadAloud {
                Button(action: toggleReadAloud) {
                    Label("Read replies", systemImage: readAloudOn ? "speaker.wave.2.fill" : "speaker.slash")
                }
            }
        } label: {
            Text(verbatim: locale.shortLabel)
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
                .frame(minWidth: 28, minHeight: 24)
                .background(Capsule().fill(PsycheColors.bgRecess))
                .contentShape(Rectangle().inset(by: -5))
        }
        .accessibilityLabel(Text("Recognition language: \(locale.label)"))
    }
}

/// Audio frames invalidate only this small view. Core Animation interpolates
/// the peaks between microphone callbacks, with no independent display timer.
private struct DictationMeter: UIViewRepresentable {
    @ObservedObject var state: VoiceWaveformState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> MeterView { MeterView() }
    func updateUIView(_ view: MeterView, context: Context) {
        view.update(state.levels, dark: scheme == .dark, animate: !reduceMotion)
    }

    final class MeterView: UIView {
        private let gradient = CAGradientLayer()
        private let bars = CAShapeLayer()
        private var levels: [Float] = []
        private var dark: Bool?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            bars.strokeColor = UIColor.white.cgColor
            bars.fillColor = nil
            bars.lineCap = .round
            gradient.mask = bars
            layer.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard gradient.frame != bounds else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            bars.frame = bounds
            bars.removeAnimation(forKey: "levels")
            drawLevels(animated: false)
            CATransaction.commit()
        }

        func update(_ next: [Float], dark: Bool, animate: Bool) {
            if self.dark != dark {
                self.dark = dark
                let gold = PsycheUIColors.messageHighlight.resolvedColor(
                    with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
                )
                let edge = gold.withAlphaComponent(0.5).cgColor
                gradient.colors = [edge, gold.cgColor, gold.cgColor, edge]
            }
            guard levels != next else { return }
            levels = next
            drawLevels(animated: animate)
        }

        private func drawLevels(animated: Bool) {
            guard !levels.isEmpty, bounds.width >= 4, bounds.height >= 4 else { return }
            let count = max(1, min(64, Int(bounds.width / 4.5)))
            let step = bounds.width / CGFloat(count)
            let path = CGMutablePath()
            let amplitude = min(10, bounds.midY - 1.5)
            for i in 0..<count {
                let position = CGFloat(i) * CGFloat(levels.count - 1) / CGFloat(max(1, count - 1))
                let index = min(Int(position), levels.count - 1)
                let a = CGFloat(levels[index])
                let b = CGFloat(levels[min(index + 1, levels.count - 1)])
                let volume = a + (b - a) * (position - CGFloat(index))
                let x = (CGFloat(i) + 0.5) * step
                let half = max(0.25, min(1, volume) * amplitude)
                path.move(to: CGPoint(x: x, y: bounds.midY - half))
                path.addLine(to: CGPoint(x: x, y: bounds.midY + half))
            }
            let previous = bars.presentation()?.path ?? bars.path
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bars.lineWidth = min(2.6, step * 0.54)
            bars.path = path
            if animated, window != nil, let previous {
                let wave = CABasicAnimation(keyPath: "path")
                wave.fromValue = previous
                wave.toValue = path
                wave.duration = 0.085
                wave.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bars.add(wave, forKey: "levels")
            }
            CATransaction.commit()
        }
    }
}
