//  AIChatView, composer controls: the attachments "+" button, the bottom row
//  (slash, edit-exit, language badge, read-aloud toggle, mic, send), the input
//  field or voice waveform, and the iPad composer resize handle / height.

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

extension AIChatView {
    func dismissChatKeyboard() {
        inputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Whether the send control must be shown: typed content, a ready
    /// attachment, a busy / stop / queue state, or voice input that still owes
    /// text (or is being sent). When false the control is hidden so the mic
    /// takes the trailing slot next to the field; typing reveals Send with a
    /// spring and slides the mic left to make room.
    var showsComposerSendControl: Bool {
        if isWaitingToSendVoice || vm.isProcessing || composerExternalSendBusy { return true }
        if voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend) { return true }
        if !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if vm.attachments.contains(where: { $0.loadState == .ready }) { return true }
        if vm.loadingVideoCount > 0 || !vm.pastedTexts.isEmpty { return true }
        return false
    }

    /// Fixed composer placeholder: "Chat with <bot name>".
    ///
    /// Uses the active bot profile's name; when the chat has no bot profile it
    /// falls back to the Soul name (the default "Psyche" persona) and finally
    /// to the generic localized "Bot". The text view is told
    /// `placeholderRotationEnabled: false`, so this placeholder never cycles.
    var composerPlaceholderText: String {
        let botName = (vm.activeBotProfile?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let soul = soulName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !botName.isEmpty ? botName : (!soul.isEmpty ? soul : AppLocalized("Bot"))
        return String(format: AppLocalized("Chat with %@"), name)
    }

    /// Bare `+` control at the leading edge of the unified capsule. Keeps the
    /// floating attachment panel behavior (toggle, glyph rotation, anchor
    /// registration for the panel's source/morph origin).
    private var attachmentGlyphButton: some View {
        let menuExpanded = composerAttachmentPanel.keyboardGlyphExpanded
        let focus = $inputFocused
        let camera = $showCamera
        let photos = $showPhotoPicker
        let files = $showDocumentPicker
        let library = libraryPresenter
        return Button {
            composerAttachmentPanel.toggle(focus: focus) { [vm] action in
                switch action {
                case .camera: focus.wrappedValue = false; camera.wrappedValue = true
                case .photos: focus.wrappedValue = false; photos.wrappedValue = true
                case .files: focus.wrappedValue = false; files.wrappedValue = true
                case .library:
                    focus.wrappedValue = false
                    library.open(LibraryReviewTicket(.chooser))
                case .commands:
                    vm.showSlashMenuOverInput()
                    focus.wrappedValue = true
                }
            }
        } label: {
            ComposerAttachmentGlyph(panel: composerAttachmentPanel)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: PsycheMetrics.Composer.buttonVisualSize,
                       height: PsycheMetrics.Composer.buttonVisualSize)
                .contentShape(ComposerControlHitShape())
                .background { ComposerAttachmentAnchor(panel: composerAttachmentPanel) }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(menuExpanded ? Text("Close menu") : Text("Add attachment"))
    }

    /// The send surface lives above the capsule. The row only reserves its
    /// final bounds, so the field is measured once per state, not per frame.
    func composerRow(showsSend: Bool) -> AnyView {
        let push = ComposerSendReveal.motion(reduceMotion: reduceMotion)
        let hiddenShift = showsSend ? 0 : PsycheComposerGeometry.sendRevealShift
        return AnyView(
            ComposerInputRowLayout(showsSend: showsSend, expanded: composerExpanded) {
                attachmentGlyphButton
                    .modifier(ComposerThinkingVisibility(mode: thinkingMode))
                textInputField
                composerCenterSlot
                    .modifier(ComposerThinkingVisibility(mode: thinkingMode))
                    .offset(x: hiddenShift)
                    .animation(push, value: showsSend)
                micButtonContainer
                    .modifier(ComposerThinkingVisibility(mode: thinkingMode))
                    .offset(x: hiddenShift)
                    .animation(push, value: showsSend)
                ComposerSendSlot()
            }
            .frame(maxWidth: .infinity)
            .onChange(of: vm.inputText) { [expansion = $composerExpanded, thinkingMode] value in
                if thinkingMode.panel?.draft != value { thinkingMode.close() }
                if value.isEmpty { expansion.wrappedValue = false }
            }
            .overlay(alignment: .top) {
                if composerResizeEnabled {
                    composerResizeHandle.modifier(ComposerThinkingVisibility(mode: thinkingMode))
                }
            }
        )
    }

    /// Share the accessory slot with correction once a voice draft is ready.
    private var composerCenterSlot: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if vm.editingMessageIndex != nil {
                editExitButton
            } else if !voiceInputActive, speechManager.state != .recording,
                      voiceVM.inlineHasResult, !vm.inputText.isEmpty, vm.inputText == voiceVM.transcript {
                VoiceTranscriptCorrection(viewModel: voiceVM, inputText: inputTextBinding) { [vm] in
                    voiceCorrectionContext(from: vm.messages, viewport: vm.captureViewportSnapshot?())
                }
            }
        }
    }

    private func toggleVoiceReadAloud() {
        PsycheHaptics.play(.selection)
        if voiceOutput.isEnabled && !voiceOutput.isMuted {
            voiceOutput.isMuted = true
        } else if voiceOutput.isEnabled {
            vm.speakEnabled = false
            VoiceOutputPreferences.isEnabled = false
        } else {
            voiceOutput.isMuted = false
            vm.speakEnabled = true
            VoiceOutputPreferences.isEnabled = true
        }
    }

    /// "Exit Edit Mode" capsule shown while editing a past message.
    private var editExitButton: some View {
        Button {
            PsycheHaptics.play(.tap)
            dismissChatKeyboard()
            vm.cancelEdit()
        } label: {
            Text("Exit Edit Mode", comment: "Cancel message editing")
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, PsycheSpacing.smPlus)
                .frame(minHeight: PsycheMetrics.Composer.buttonVisualSize)
                .background {
                    RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                        .fill(PsycheColors.interactiveSecondaryBg)
                }
                .contentShape(ComposerControlHitShape())
        }
    }

    func toggleComposerVoice() {
        if !voiceInputActive { vm.voiceUsedInComposition = true }
        voiceVM.toggleInline(draft: Binding(
            get: { [vm] in vm.inputText }, set: { [vm] in vm.inputText = $0 }
        ))
    }

    private var micButtonContainer: some View {
        MicButton(speechManager: speechManager, onTap: toggleComposerVoice, onFinishHoldDictation: { [vm] result in
            vm.voiceUsedInComposition = true
            vm.inputText += result
        }, isVoiceActive: voiceInputActive, showsCancel: voiceInputActive && !voiceVM.inlineListening)
    }

    /// Send / Enqueue / Stop circular button.
    ///
    /// All three states are icon-only, and two of them
    /// (send / enqueue) use the SAME glyph, so without explicit labels
    /// VoiceOver reads "arrow up circle fill" for both and a blind user cannot
    /// tell what pressing it will do. Each branch therefore names its own
    /// action; the destructive one also carries a hint.
    /// [T-sub-agents-busy] Extracted into its own struct so it can observe
    /// `AgentJobRegistry` without adding another `@StateObject` to
    /// `AIChatView` — the same reason `SessionLockGateOverlay` was split out
    /// (this body's generic depth already blew iOS 26's metadata budget once).
    func sendButtonOverlay(visible: Bool) -> AnyView {
        AnyView(
            ChatSendButton(vm: vm,
                           canSend: canSend,
                           isWaitingToSendVoice: isWaitingToSendVoice,
                           onSend: { performSend() },
                           onBusyChange: { composerExternalSendBusy = $0 })
                .modifier(ComposerSendReveal(visible: visible))
        )
    }

    /// The multi-line text field for text mode. Its own `AnyView` erases the
    /// nested `PastableTextView` generic so SwiftUI's runtime type metadata
    /// decoder doesn't recurse past its stack limit (see crash 2026-04-17
    /// where `AIChatView.inputBar.getter` blew the stack via
    /// `__swift_instantiateConcreteTypeFromMangledNameV2`).
    private var textInputField: AnyView {
        // Deepest app frame of the chat page's
        // body; record how much main-thread stack is left here (new lows only).
        MainStackHeadroom.note("chat-input")
        _ = returnKeyBehavior  // [T-send-longpress-return-mode] dependency, see declaration
        let field = PastableTextView(
            text: inputTextBinding,
            isFocused: $inputFocused,
            hasSelection: $inputHasSelection,
            isScrollable: $inputIsScrollable,
            isAtScrollBottom: $inputAtScrollBottom,
            placeholder: composerPlaceholderText,
            placeholderRotationEnabled: false,
            // [T-ios-context-usage-hint] One request per finished turn; the
            // Coordinator debounces and shows it for a few seconds.
            contextUsageHint: vm.contextUsageHint,
            // [T-ios-crash-objectdestroy-composer-uaf] Every stored closure
            // below captures ONLY a class reference (`vm`, `composerActions`),
            // never this view. Passing `handleReturnKey` & co. (instance
            // methods) or reading `vm` through `self` put a whole AIChatView
            // copy into each closure context; when SwiftUI's graph teardown
            // released it, the stale copy was destroyed after its @State boxes
            // were gone — `objectdestroy.NNTm` under `destroy for
            // PastableTextView` (build 25, iOS 16.0.3 / 17.3.1).
            onPasteImage: { [vm] image in vm.addImageAttachment(image) },
            onPasteFile: { [vm] url in vm.addFileAttachment(from: url) },
            // [T-paste-placeholder] Long pasted text stays inline: the vm
            // stashes it and the composer inserts the returned `[pasted#N]`.
            onPasteLongText: { [vm] text in vm.stashPastedText(text) },
            onReturnKey: { [composerActions] in _ = composerActions.send(.returnKey) },
            onArrowUp: { [composerActions] in composerActions.send(.arrowUp) },
            onArrowDown: { [composerActions] in composerActions.send(.arrowDown) },
            onTab: { [composerActions] in composerActions.send(.tab) },
            onCaretChange: { [composerActions] caret in _ = composerActions.send(.caret(caret)) },
            // Capture only the panel object, never this view (same rule as the
            // closures above). Fired from textViewShouldBeginEditing, so the
            // raise starts with the tap rather than after the focus binding's
            // async sync.
            onFocusIntent: { [composerAttachmentPanel] in composerAttachmentPanel.expectKeyboard() },
            onSelectionReplace: { before, after in
                // [T-text-input-correction-source] Feed composer select-and-
                // replace edits into the SAME correction learner as voice
                // transcript fixes, tagged source=text_input. Fire-and-forget
                // off the keystroke path (design §12.2). The recorder applies
                // the phonetic-admission + consent gate, so a plain reword is
                // dropped and nothing is stored without opt-in. locale "zh" is
                // the only phonetic normalizer currently active; the composer
                // has no ASR language context, and a non-normalizable locale
                // would just be discarded downstream.
                Task.detached(priority: .utility) {
                    await VoiceCorrectionRecorder.shared.recordEdit(
                        before: before, after: after,
                        locale: "zh", source: "text_input")
                }
            },
            desiredCaret: vm.pendingCaret,
            // [T-ipad-composer-resize] Raise the text view's growth cap in
            // lockstep with the dragged frame, otherwise text would scroll at
            // 120pt inside a taller box and the extra space would be dead.
            maxHeightOverride: composerTextHeight,
            // Zen's editing cap: the capsule grows to
            // 46% of the space above the keyboard, then the text scrolls.
            maxHeightCap: composerMaxTextHeight,
            composerExpanded: composerExpanded,
            onExpand: { [expansion = $composerExpanded] in expansion.wrappedValue = true },
            sendSource: sendSource,
            thinkingMode: thinkingMode
        )
        return AnyView(
            composerFieldBody(field: field)
                .modifier(ComposerVoiceField(
                    viewModel: voiceVM, speechManager: speechManager, inputText: inputTextBinding,
                    toggleReadAloud: toggleVoiceReadAloud,
                    readAloudOn: voiceOutput.isEnabled && !voiceOutput.isMuted
                ))
                .accessibilityActions {
                    if !voiceInputActive, speechManager.state != .recording, !isReadOnly, !vm.isHelper,
                       vm.activeBotId != nil || vm.activeBotProfile != nil,
                       vm.resolveCurrentEntry()?.selectableThinkingLevels.isEmpty == false {
                        Button("Thinking Level") { thinkingMode.open(vm) }
                    }
                }
        )
    }

    /// [T-ipad-composer-resize] Wraps the text field with its (optional) fixed
    /// height and the unfocused tap shield. The resize handle is attached to
    /// the row itself by `composerRow`.
    ///
    /// `.fixedSize(vertical:)` and an explicit `.frame(height:)` are mutually
    /// exclusive: fixedSize asks the view for its intrinsic height, which is
    /// exactly what we're overriding once the user has resized. So the two
    /// modes are separate branches rather than modifiers stacked on one view.
    private func composerFieldBody(field: PastableTextView) -> some View {
        Group {
            if let height = composerTextHeight {
                field.frame(height: height)
            } else {
                field.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            // While unfocused, intercept taps (focus keyboard) above the UIKit
            // UITextView so a tap reliably raises the keyboard.
            if !inputFocused && !voiceInputActive && speechManager.state != .recording {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        composerAttachmentPanel.expectKeyboard()
                        inputFocused = true
                    }
            }
        }
    }


    /// The grab affordance. Dragging UP makes the composer taller, so the drag
    /// translation is negated. Double-tapping toggles between the two extremes.
    private var composerResizeHandle: some View {
        Capsule()
            .fill(PsycheColors.iconSecondary.opacity(0.35))
            .frame(width: 36, height: 5)
            .padding(.top, 4)
            .contentShape(Rectangle().inset(by: -12))  // enlarge the hit area
            // Order matters: the double-tap must be registered BEFORE the drag,
            // otherwise the drag (minimumDistance 2) claims the touch sequence
            // first and the second tap never forms.
            .onTapGesture(count: 2) { toggleComposerHeight() }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in composerDragOffset = -value.translation.height }
                    .onEnded { value in
                        let resolved = min(
                            max(currentComposerHeight - value.translation.height,
                                Self.composerDefaultHeight),
                            composerMaxHeight)
                        composerDragOffset = 0
                        persistComposerHeight(resolved)
                    }
            )
            .accessibilityLabel(AppLocalized("Resize input box"))
            .accessibilityHint(AppLocalized("Drag to resize, double tap to toggle"))
    }

    /// Double-tap: jump between the 50% cap and the default height. Anything
    /// short of the cap counts as "not expanded" and expands, so a partially
    /// dragged composer grows rather than collapsing unexpectedly.
    private func toggleComposerHeight() {
        let isExpanded = currentComposerHeight >= composerMaxHeight - 0.5
        withAnimation(.easeOut(duration: 0.2)) {
            persistComposerHeight(isExpanded ? Self.composerDefaultHeight : composerMaxHeight)
        }
    }

    /// Store a resolved composer height as a screen fraction. Collapsing to the
    /// default clears the preference entirely, so the composer returns to
    /// content-driven sizing rather than being pinned at the default.
    private func persistComposerHeight(_ height: CGFloat) {
        composerHeightFraction = height <= Self.composerDefaultHeight + 0.5
            ? 0
            : height / UIScreen.main.bounds.height
    }

    /// The composer's height right now, used as the drag's starting point.
    private var currentComposerHeight: CGFloat {
        composerHeightFraction > 0
            ? min(max(UIScreen.main.bounds.height * composerHeightFraction,
                      Self.composerDefaultHeight), composerMaxHeight)
            : Self.composerDefaultHeight
    }
}
