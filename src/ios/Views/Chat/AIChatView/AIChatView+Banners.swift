//  AIChatView, banners and overlays above the content: the kernel boot overlay,
//  the stacked top banners under the navigation bar (scheduled task, error
//  card, transient notice), the error card and its DEBUG "copy session data"
//  action, and the DEBUG fork (read-only) banner.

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
    // MARK: - Kernel Boot Overlay

    @ViewBuilder
    var kernelBootOverlay: some View {
        switch vm.kernelStatus {
        case .booting:
            ZStack {
                ChatColors.background
                    .ignoresSafeArea()
                VStack(spacing: 16) {
                    // Same three-dot language as SessionLoadingCard — this
                    // overlay can appear right after the loading card on a
                    // cold entry, so a system spinner here read as "the old
                    // spinner came back".
                    LoadingDotsView(dotSize: 9, color: ChatColors.secondaryText)
                        .frame(height: 20)
                    Text("Booting Kernel")
                        .font(.subheadline)
                        .foregroundStyle(ChatColors.secondaryText)
                }
            }
            .transition(.opacity)
        case .failed(let msg):
            ZStack {
                ChatColors.background
                    .ignoresSafeArea()
                VStack(spacing: 12) {
                    PsycheIconView(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
            }
            .transition(.opacity)
        default:
            EmptyView()
        }
    }

    // MARK: - Top banners  [T-error-banner-under-navbar]

    /// Everything pinned under the navigation bar, top to bottom:
    /// 1. the scheduled task's next run — it persists while the task lives,
    ///    so it stays put on top and nothing transient pushes it around;
    /// 2. the error banner — transient, dismissable, next to the content it
    ///    is about;
    /// 3. the transient notice (~4 s).
    /// One stack, one measured height, so the list's top inset covers them
    /// all and they can never overlap each other.
    @ViewBuilder
    var topBanners: some View {
        VStack(spacing: 0) {
            ConversationRecoveryNotice(vm: vm) {
                dismissChatKeyboard()
                if let bot = vm.activeBotProfile {
                    editingChatBot = BotStore.shared.bot(id: bot.id) ?? bot
                } else {
                    DeepLinkCoordinator.shared.pendingSettingsTarget = .providers
                }
            }
            .padding(.horizontal, ChatHeaderLayout.sideInset)

            if let sid = vm.sessionId {
                ScheduledTaskBanner(sessionId: sid)
            }
            if vm.activeBotId != nil, let sid = vm.sessionId {
                BotHandoffBanner(sessionId: sid)
            }
            // [T-in-chat-search] Right under the navigation bar (below the
            // scheduled-task banner when the chat has one).
            if isChatSearchActive {
                ChatSearchBar(search: vm.chatSearch, onDone: {})
            }
            if let error = vm.errorMessage, vm.modelRetryMessageID == nil,
               vm.messages.last?.error == nil, vm.autoRetryAttempt == 0 {
                errorBanner(error)
            }
            // Transient notice (e.g. request-level image budget
            // elision). Auto-dismisses after ~4s.
            if let notice = vm.transientNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.75))
                    .onAppear {
                        let captured = notice
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                            if vm.transientNotice == captured {
                                vm.transientNotice = nil
                            }
                        }
                    }
            }
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ error: String) -> some View {
        // [T-error-detail-visible issue #368] `.top` alignment and lineLimit(8),
        // was a centered HStack with lineLimit(2). The banner shows the same
        // composed string as the bubble error — a "⚠️ <model> (<instance>):
        // <reason>" line per attempted group entry, then the real upstream
        // description last — so two lines only ever showed the trail and clipped
        // the reason. With a multi-line body the icon and the dismiss button must
        // sit at the top rather than float against the vertical centre.
        HStack(alignment: .top, spacing: 6) {
            PsycheIconView(systemName: "exclamationmark.triangle.fill", size: PsycheIconMetrics.badge)
                .foregroundStyle(.red)
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer()
            Button { vm.errorMessage = nil } label: {
                PsycheIconView(systemName: "xmark", size: PsycheIconMetrics.badge)
                    .foregroundStyle(ChatColors.secondaryText)
                    // A ~14 pt glyph was the whole target. The
                    // hit shape grows 16 pt on every side (≈ 46 x 45 pt, past
                    // the 44 pt minimum) while layout and look stay the same.
                    .contentShape(Rectangle().inset(by: -16))
            }
            // Otherwise announced as "xmark".
            .accessibilityLabel(Text("Dismiss error", comment: "VoiceOver label for the button that dismisses the error banner"))
        }
        .contentShape(Rectangle())
        .onLongPressGesture {
            UIPasteboard.general.string = error
            PsycheHaptics.play(.tap)
        }
        // The error glyph carries the status color over the shared material.
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(PsycheFloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
            interactive: false
        ))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    #if DEBUG
    /// Build a JSON representation of the full agent conversation history and copy it.
    func copySessionDataToClipboard() {
        Task {
            guard let sid = vm.sessionId else {
                UIPasteboard.general.string = "(no session)"
                return
            }
            let rawMessages = await ChatStore.shared.loadMessages(sessionId: sid)
            var entries: [[String: Any]] = []
            for msg in rawMessages {
                var partsJson: [[String: Any]] = []
                for part in msg.parts {
                    switch part {
                    case .text(let text):
                        partsJson.append(["type": "text", "text": text])
                    case .toolUse(let tu):
                        // Parse input JSON string back to dict for clean output
                        let inputObj = (try? JSONSerialization.jsonObject(
                            with: Data(tu.input.utf8))) ?? tu.input
                        partsJson.append(["type": "tool_use", "id": tu.toolUseId,
                                          "name": tu.name, "input": inputObj])
                    case .toolResult(let tr):
                        partsJson.append(["type": "tool_result", "tool_use_id": tr.toolUseId,
                                          "output": tr.output, "is_error": !tr.success])
                    case .mediaRef(let ref):
                        partsJson.append(["type": "media", "mime": ref.mimeType,
                                          "file": ref.originalFileName ?? ref.relativePath])
                    }
                }
                var entry: [String: Any] = [
                    "role": msg.role.rawValue,
                    "parts": partsJson,
                    "created": ISO8601DateFormatter().string(from: msg.createdAt)
                ]
                if let usage = msg.tokenUsage {
                    entry["usage"] = [
                        "input_tokens": usage.inputTokens,
                        "output_tokens": usage.outputTokens,
                        "cache_creation_tokens": usage.cacheCreationTokens,
                        "cache_read_tokens": usage.cacheReadTokens
                    ]
                }
                entries.append(entry)
            }
            if let data = try? JSONSerialization.data(withJSONObject: entries,
                                                      options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                UIPasteboard.general.string = str
            }
        }
    }
    #endif

    // MARK: - Fork Banner (Read-Only Mode)

    #if DEBUG
    var forkBanner: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                PsycheIconView(systemName: "eye")
                    .foregroundStyle(.secondary)
                Text("Read-only session from another device")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    guard let sid = sessionId, let devId = remoteDeviceId else { return }
                    Task {
                        if let forked = await SessionForkManager.shared.forkSession(
                            remoteSessionId: sid, remoteDeviceId: devId
                        ) {
                            // Navigate to the forked session
                            NotificationCenter.default.post(
                                name: .sessionDidCreate,
                                object: forked.id,
                                userInfo: ["navigate": true]
                            )
                        }
                    }
                } label: {
                    PsycheLabel("Fork to Continue", icon: .routeSplit, iconSize: 15)
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }
    #endif
}

/// One measured notice for cold recovery, failed replies and provider errors.
@MainActor
private struct ConversationRecoveryNotice: View {
    @ObservedObject var vm: AIChatViewModel
    let editBot: () -> Void
    @ObservedObject private var tracker = SessionActivityTracker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dismissed: UUID?
    @ObservedObject private var retryLog = RetryLogStore.shared
    @State private var showRetryLog = false

    private var retrying: Bool {
        vm.autoRetryAttempt > 0 || (vm.isProcessing && retryLog.isRetrying(key: vm.retryLogKey))
    }

    private var modelNotice: Bool {
        vm.modelRetryMessageID != nil && vm.modelRetryMessageID == vm.messages.last?.id
    }

    private var failure: String? {
        guard let tail = vm.messages.last, tail.role == .assistant else { return nil }
        return tail.error
    }

    private var interrupted: Bool { !modelNotice && failure == nil && vm.canResume }
    private var visible: Bool {
        guard let tail = vm.messages.last, !vm.isLoadingSession, !tail.isQueued else { return false }
        if retrying { return true }
        guard !vm.isProcessing, dismissed != tail.id else { return false }
        if modelNotice || failure != nil { return true }
        if let sid = vm.sessionId, tracker.isActive(sid) { return false }
        return interrupted && !vm.currentTurnIsPeerAssignment
    }

    private var issue: ChatModelIssue? {
        if modelNotice, case .failure(let issue) = vm.resolveChatModel() { return issue }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if visible {
                notice
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            } else {
                BackgroundInterruptionBanner()
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: visible)
        .onChange(of: vm.isProcessing) { running in
            if running { dismissed = nil }
        }
        .onChange(of: vm.modelRetryMessageID) { _ in dismissed = nil }
        .sheet(isPresented: $showRetryLog) {
            RetryLogSheet(key: vm.retryLogKey)
        }
    }

    private var notice: some View {
        let peer = vm.currentTurnIsPeerAssignment
        return HStack(spacing: PsycheSpacing.sm) {
            if retrying {
                Button {
                    PsycheHaptics.play(.panel)
                    showRetryLog = true
                } label: {
                    HStack(spacing: PsycheSpacing.sm) {
                        ProgressView().controlSize(.small)
                        if vm.autoRetryAttempt > 0 {
                            Text("Retry in \(vm.autoRetryCountdown)s (\(vm.autoRetryAttempt)/\(AIChatViewModel.retryDelays.count))")
                        } else {
                            Text("Retrying")
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Capsule())
                }
                .accessibilityHint(Text("Retry details"))
            } else {
                if let issue {
                    let provider = issue == .noProvider || issue == .disabled || issue == .missingCredential
                    Button {
                        PsycheHaptics.play(provider ? .navigate : .panel)
                        if provider { DeepLinkCoordinator.shared.pendingSettingsTarget = .providers }
                        else { editBot() }
                    } label: {
                        HStack(spacing: PsycheSpacing.sm) {
                            PsycheIconView(.warning, size: 20)
                                .foregroundStyle(PsycheColors.statusWarningText)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: issue.message).font(.subheadline.weight(.medium))
                                Text(provider ? AppLocalized("Settings") : AppLocalized("Select Model"))
                                    .font(.caption.weight(.semibold))
                            }
                            .multilineTextAlignment(.leading)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                } else if interrupted {
                    PsycheIconView(systemName: "pause.circle.fill", size: 20)
                        .foregroundStyle(PsycheColors.statusWarningText)
                    Text("Interrupted — tap Resume to continue")
                } else if let failure {
                    PsycheIconView(.warning, size: 20)
                        .foregroundStyle(PsycheColors.statusErrorText)
                    Text(verbatim: failure)
                        .lineLimit(3)
                        .contextMenu {
                            Button("Copy Error") {
                                UIPasteboard.general.string = failure
                                PsycheHaptics.play(.tap)
                            }
                        }
                } else {
                    PsycheIconView(.checkCircle, size: 20)
                    Text(peer ? AppLocalized("Ask the requesting Bot to try again.") : AppLocalized("Model ready. Retry your message."))
                }
                Spacer(minLength: 0)
                if !peer {
                    Button {
                        if interrupted { vm.resume() } else { vm.retry() }
                        if vm.isProcessing { PsycheHaptics.play(.tap) }
                        vm.forceScrollToBottom.send()
                    } label: {
                        HStack(spacing: 4) {
                            PsycheIconView(systemName: interrupted ? "play.fill" : "arrow.clockwise", size: 14)
                            Text(interrupted ? AppLocalized("Resume") : AppLocalized("Retry"))
                                .font(.footnote.weight(.semibold))
                        }
                        .fixedSize()
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, PsycheSpacing.md)
                        .frame(minHeight: 34)
                        .background(Color.yellow, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .disabled(vm.isProcessing)
                }
                Button {
                    dismissed = vm.messages.last?.id
                    BackgroundInterruptionTracker.shared.dismiss()
                    if modelNotice { vm.errorMessage = nil }
                } label: {
                    PsycheIconView(.close, size: 20)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Dismiss error"))
            }
        }
        .accessibilityIdentifier("chat.recovery")
        .font(.footnote)
        .foregroundStyle(PsycheColors.textPrimary)
        .buttonStyle(.plain)
        .padding(.vertical, PsycheSpacing.xs)
        .padding(.leading, PsycheSpacing.lg)
        .padding(.trailing, PsycheSpacing.xxs)
        .frame(maxWidth: .infinity)
        .modifier(ConversationNoticeGlass())
    }
}
