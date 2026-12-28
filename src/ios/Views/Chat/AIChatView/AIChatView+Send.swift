//  AIChatView, sending: whether the composer can send or enqueue, waiting for
//  voice recognition to finish before sending, and
//  performSend.

import Combine
import SwiftUI

private let psycheLogger = AppLogger(category: "PsycheURL")

extension AIChatView {
    var canSend: Bool {
        guard speechManager.state != .recording else { return false }
        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = vm.isReady || vm.isProcessing
        // Block sending while any picked photo is
        // still loading. Only count `.ready` attachments as sendable content, so
        // a composer holding ONLY failed/loading chips (and no text) can't send.
        let hasReadyAttachment = vm.attachments.contains { $0.loadState == .ready }
        return ready && !vm.hasLoadingAttachments && (hasText || hasReadyAttachment || voiceOwesText)
    }

    private var voiceOwesText: Bool {
        voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend)
    }

    /// [T-voice-send-lock] Send was tapped and the message is on its way, but
    /// not out yet: the mic is being stopped and recognition has to finish
    /// first. The send button shows this as busy and takes no taps - and only
    /// for this: every way the wait can end (sent, failed, timed out,
    /// cancelled, text edited, recording restarted, voice mode or the chat
    /// left) clears `isFinishingForSend` in one place, VoiceInputViewModel's
    /// `concludeFinishForSend`.
    var isWaitingToSendVoice: Bool {
        voiceInputActive && voiceVM.isFinishingForSend
    }

    /// [T-voice-send-waits-for-asr] If voice input still owes text, stop the
    /// mic, let every captured sample finish recognition, then come back
    /// through `submitAfterVoice` to send (or queue). Returns true when the
    /// send was deferred and the caller must stop.
    ///
    /// The completion captures only the action channel, never this view (see
    /// ComposerActionChannel for why that matters).
    private func deferSendUntilVoiceFinished() -> Bool {
        guard voiceInputActive,
              voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend else { return false }
        voiceVM.finishCaptureForSend { [composerActions] ok in
            if ok { composerActions.send(.submitAfterVoice) }
        }
        return true
    }

    /// Recognition appends directly to the active draft. If the keyboard
    /// edited it before the gate finished, leave the new draft for review.
    func submitAfterVoice() {
        guard voiceInputActive, vm.inputText == voiceVM.transcript else { return }
        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasReadyAttachment = vm.attachments.contains { $0.loadState == .ready }
        if (vm.isReady || vm.isProcessing) && !vm.hasLoadingAttachments && (hasText || hasReadyAttachment) {
            performSend(afterVoice: true)
        } else {
            psycheLogger.info("[voice-send] nothing to send after recognition finished (text=\(hasText) attachment=\(hasReadyAttachment) ready=\(vm.isReady))")
        }
    }

    /// Whether the composer actually holds something worth moving to another
    /// session — non-blank text or at least one attachment. Gates the
    /// "Move to…" pill so it never appears over an empty composer.
    var hasMovableShareContent: Bool {
        !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !vm.attachments.isEmpty
    }


    /// `afterVoice`: the call that follows a finished voice wait (see
    /// `submitAfterVoice`) - it must not start another one.
    func performSend(afterVoice: Bool = false) {
        guard speechManager.state != .recording else { return }
        if !afterVoice, thinkingMode.coversEditor { thinkingMode.close(); return }
        guard !requestFirstRunAccessIfNeeded() else { return }
        if !afterVoice, deferSendUntilVoiceFinished() { return }
        // Intercept slash commands — execute instead of sending to LLM
        if !vm.isProcessing, vm.tryExecuteInputAsSlashCommand() { return }

        // Sending consumes the draft and reveals the latest message without
        // changing keyboard focus, including when the next send is queued.
        hasInjectedShareContent = false
        let outgoing = sendSource.capture(
            text: vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines),
            files: vm.attachments.filter { $0.loadState == .ready }.map(\.id)
        )
        vm.forceScrollToBottom.send()
        let lastID = vm.messages.last?.id
        vm.send()
        if vm.inputText.isEmpty { composerExpanded = false }
        // The regular and follow-up paths both append synchronously. An
        // intercepted, blocked or deferred send has no new user row.
        if let row = vm.messages.last, row.role == .user, row.id != lastID {
            PsycheHaptics.play(.send)
            outgoing?.register(messageID: row.id.uuidString)
            // Keep the retry clip with the draft if the send was blocked.
            if voiceInputActive || voiceVM.hasFeedback {
                voiceVM.clearAndRearm()
            }
        }
    }

    @discardableResult
    func requestFirstRunAccessIfNeeded() -> Bool {
        guard !isReadOnly, vm.activeBotId == BotProfile.defaultMainId,
              BotStore.shared.needsMainBotAccessChoice else { return false }
        showFirstRunAccess = true
        return true
    }
}
