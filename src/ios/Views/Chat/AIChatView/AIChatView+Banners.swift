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
                PsycheColors.bgCanvas
                    .ignoresSafeArea()
                VStack(spacing: PsycheSpacing.lg) {
                    // Same three-dot language as SessionLoadingCard — this
                    // overlay can appear right after the loading card on a
                    // cold entry, so a system spinner here read as "the old
                    // spinner came back".
                    LoadingDotsView(dotSize: 9, color: PsycheColors.textSecondary)
                        .frame(height: 20)
                    Text("Booting Kernel")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .transition(.opacity)
        case .failed(let msg):
            ZStack {
                PsycheColors.bgCanvas
                    .ignoresSafeArea()
                VStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(PsycheColors.destructiveLabel)
                    Text(msg)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.destructiveLabel)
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
                let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                Text(notice)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .padding(.horizontal, PsycheSpacing.md).padding(.vertical, PsycheSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: false))
                    .background(PsycheColors.bgElevatedPrimary, in: shape)
                    .padding(.horizontal, ChatHeaderLayout.sideInset)
                    .padding(.vertical, PsycheSpacing.xs)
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
        // [T-error-detail-visible issue #368] `.top` alignment and `.lineLimit(8)`
        // so multi-line fallback trails + upstream reasons stay readable.
        let summary = RecoveryErrorSummary.parse(error)
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        return HStack(alignment: .top, spacing: PsycheSpacing.xsPlus) {
            HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
                PsycheIconView(.warning, size: PsycheIconMetrics.prominent)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(verbatim: summary.title)
                        .font(PsycheTypography.sectionHeader.weight(summary.detail == nil ? .medium : .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(8)
                        .lineSpacing(2)
                    if let detail = summary.detail {
                        Text(verbatim: detail)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(8)
                            .lineSpacing(1.5)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.4) {
                UIPasteboard.general.string = error
                PsycheToast.showCopied(in: nil)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: Text("Copy Error")) {
                UIPasteboard.general.string = error
                PsycheToast.showCopied(in: nil)
            }
            Button { vm.errorMessage = nil } label: {
                PsycheIconView(.close, size: PsycheIconMetrics.inline)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle().inset(by: -8))
            }
            // Otherwise announced as "xmark".
            .accessibilityLabel(Text("Dismiss error", comment: "VoiceOver label for the button that dismisses the error banner"))
        }
        .buttonStyle(.plain)
        .padding(.leading, PsycheSpacing.mdPlus)
        .padding(.trailing, PsycheSpacing.xsPlus)
        .padding(.vertical, PsycheSpacing.smPlus)
        .modifier(PsycheFloatingGlassSurface(
            shape: shape,
            interactive: false,
            tint: PsycheColors.glassErrorTint,
            opaqueFallback: PsycheColors.statusErrorBg
        ))
        .background(PsycheColors.statusErrorBg, in: shape)
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.top, PsycheSpacing.xsPlus)
        .padding(.bottom, PsycheSpacing.xs)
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
                    .foregroundStyle(PsycheColors.textSecondary)
                Text("Read-only session from another device")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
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
                    PsycheLabel("Fork to Continue", icon: .routeSplit, iconSize: PsycheIconMetrics.compact)
                        .font(PsycheTypography.bodyMedium.weight(.medium))
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .controlSize(.small)
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, PsycheSpacing.md)
            .background(PsycheColors.bgCanvas)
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
    private static let failureDetailLineLimit = 2
    // Match the 26pt outline used by ConversationNoticeGlass and its standalone banner.
    private static let noticeShape = RoundedRectangle(
        cornerRadius: PsycheRadius.concentric(inner: PsycheRadius.card, padding: PsycheSpacing.xxs),
        style: .continuous
    )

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
                // Keep the opaque surface attached to the banner as it swipes away.
                BackgroundInterruptionBanner()
                    .environment(\.psycheReduceTransparency, true)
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
        let isFailure = !retrying && issue == nil && !interrupted && failure != nil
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
                    .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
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
                            PsycheIconView(.warning, size: PsycheIconMetrics.menu)
                                .foregroundStyle(PsycheColors.statusWarningText)
                            VStack(alignment: .leading, spacing: PsycheSpacing.glassRim) {
                                Text(verbatim: issue.message).font(PsycheTypography.bodyMedium.weight(.medium))
                                Text(provider ? AppLocalized("Settings") : AppLocalized("Select Model"))
                                    .font(PsycheTypography.labelMedium)
                            }
                            .multilineTextAlignment(.leading)
                        }
                        .frame(minHeight: PsycheControlHeight.standard)
                        .contentShape(Rectangle())
                    }
                } else if interrupted {
                    PsycheIconView(systemName: "pause.circle.fill", size: PsycheIconMetrics.menu)
                        .foregroundStyle(PsycheColors.statusWarningText)
                    Text("Interrupted — tap Resume to continue")
                } else if let failure {
                    let summary = RecoveryErrorSummary.parse(failure)
                    HStack(alignment: .center, spacing: PsycheSpacing.smPlus) {
                        PsycheIconView(.warning, size: PsycheIconMetrics.prominent)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                            Text(verbatim: summary.title)
                                .font(PsycheTypography.sectionHeader.weight(summary.detail == nil ? .medium : .semibold))
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(summary.detail == nil ? 3 : 1)
                                .lineSpacing(2)
                            if let detail = summary.detail {
                                Text(verbatim: detail)
                                    .font(PsycheTypography.bodySmall)
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .lineLimit(Self.failureDetailLineLimit)
                                    .lineSpacing(1.5)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard, alignment: .leading)
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: 0.4) {
                        UIPasteboard.general.string = failure
                        PsycheToast.showCopied(in: nil)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: Text("Copy Error")) {
                        UIPasteboard.general.string = failure
                        PsycheToast.showCopied(in: nil)
                    }
                } else {
                    PsycheIconView(.checkCircle, size: PsycheIconMetrics.menu)
                    Text(peer ? AppLocalized("Ask the requesting Bot to try again.") : AppLocalized("Model ready. Retry your message."))
                }
                if !isFailure {
                    Spacer(minLength: 0)
                }
                HStack(spacing: PsycheSpacing.xs) {
                    if !peer {
                        Button {
                            if interrupted { vm.resume() } else { vm.retry() }
                            if vm.isProcessing { PsycheHaptics.play(.tap) }
                            vm.forceScrollToBottom.send()
                        } label: {
                            HStack(spacing: PsycheSpacing.xs) {
                                PsycheIconView(systemName: interrupted ? "play.fill" : "arrow.clockwise", size: PsycheIconMetrics.badge)
                                Text(interrupted ? AppLocalized("Resume") : AppLocalized("Retry"))
                                    .font(PsycheTypography.sectionHeader.weight(.semibold))
                            }
                            .fixedSize()
                            .foregroundStyle(PsycheColors.glassButtonLabel)
                            .padding(.horizontal, PsycheSpacing.md)
                            .frame(minHeight: 34)
                            .background(PsycheColors.glassButtonGold, in: Capsule())
                            .frame(minHeight: PsycheControlHeight.standard)
                            .contentShape(Rectangle())
                        }
                        .disabled(vm.isProcessing)
                    }
                    Button {
                        dismissed = vm.messages.last?.id
                        BackgroundInterruptionTracker.shared.dismiss()
                        if modelNotice { vm.errorMessage = nil }
                    } label: {
                        PsycheIconView(.close, size: PsycheIconMetrics.menu)
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .accessibilityLabel(Text("Dismiss error"))
                }
            }
        }
        .accessibilityIdentifier("chat.recovery")
        .font(PsycheTypography.sectionHeader)
        .foregroundStyle(PsycheColors.textPrimary)
        .buttonStyle(.plain)
        .padding(.vertical, isFailure ? PsycheSpacing.sm : PsycheSpacing.xs)
        .padding(.leading, isFailure ? PsycheSpacing.mdPlus : PsycheSpacing.lg)
        .padding(.trailing, PsycheSpacing.xsPlus)
        .frame(maxWidth: .infinity)
        .modifier(ConversationNoticeGlass(
            tint: isFailure ? PsycheColors.glassErrorTint : nil,
            opaqueFallback: isFailure ? PsycheColors.statusErrorBg : nil
        ))
        // Back the entire glass, including its embedded interruption actions,
        // with a solid surface so scrolling glyphs cannot show through.
        .background(isFailure ? PsycheColors.statusErrorBg : PsycheColors.bgElevatedPrimary, in: Self.noticeShape)
    }
}

// BEGIN RecoveryErrorSummary
/// Splits a raw error string (including persisted `NSError.description` dumps
/// like `Error Domain=NSURLErrorDomain Code=-1005 "网络连接已中断。" UserInfo={...}`)
/// into a clean headline + optional secondary detail for the recovery banner.
/// Long-press copy always preserves the full raw error text.
struct RecoveryErrorSummary: Equatable {
    let title: String
    let detail: String?

    static func parse(_ raw: String) -> RecoveryErrorSummary {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return RecoveryErrorSummary(title: raw, detail: nil) }

        if trimmed.hasPrefix("Error Domain=") {
            let head: String
            if let uiRange = trimmed.range(of: "UserInfo=") {
                head = String(trimmed[..<uiRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                head = trimmed
            }
            let domain = extractToken(after: "Error Domain=", in: head)
            let code = extractToken(after: "Code=", in: head)
            let quoted = extractQuotedText(in: head)
            let meta = [domain, code].compactMap { $0 }.joined(separator: " · ")
            if let quoted, !quoted.isEmpty {
                return RecoveryErrorSummary(title: quoted, detail: meta.isEmpty ? nil : meta)
            }
            if !meta.isEmpty {
                return RecoveryErrorSummary(title: meta, detail: nil)
            }
        }

        let lines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else {
            return RecoveryErrorSummary(title: trimmed, detail: nil)
        }
        let restLines = lines.dropFirst()

        if let sep = first.range(of: ": ") {
            let prefix = String(first[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
            let body = String(first[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            let lowerPrefix = prefix.lowercased()
            if !prefix.isEmpty, !body.isEmpty, prefix.count <= 36,
               !lowerPrefix.hasPrefix("http"), !prefix.contains("://") {
                let extra = restLines.isEmpty ? nil : restLines.joined(separator: " · ")
                let combinedDetail = [body, extra].compactMap { $0 }.joined(separator: " · ")
                return RecoveryErrorSummary(title: prefix, detail: combinedDetail)
            }
        }

        if !restLines.isEmpty {
            return RecoveryErrorSummary(title: first, detail: restLines.joined(separator: " · "))
        }

        return RecoveryErrorSummary(title: first, detail: nil)
    }

    private static func extractToken(after prefix: String, in text: String) -> String? {
        guard let range = text.range(of: prefix) else { return nil }
        let tail = text[range.upperBound...]
        let token = tail.prefix { !$0.isWhitespace && $0 != "\"" && $0 != "," }
        return token.isEmpty ? nil : String(token)
    }

    private static func extractQuotedText(in text: String) -> String? {
        guard let open = text.firstIndex(of: "\"") else { return nil }
        let afterOpen = text.index(after: open)
        guard afterOpen < text.endIndex,
              let close = text[afterOpen...].firstIndex(of: "\"") else { return nil }
        let inside = text[afterOpen..<close].trimmingCharacters(in: .whitespacesAndNewlines)
        return inside.isEmpty ? nil : inside
    }
}
// END RecoveryErrorSummary
