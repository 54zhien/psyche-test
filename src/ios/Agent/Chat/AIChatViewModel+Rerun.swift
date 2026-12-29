//  AIChatViewModel, re-running from an earlier point: retry from a user
//  message, delete from a message, retry from a tool block, and the shared
//  launcher (launchRerunAgentLoop) plus tool-snapshot rebuild they use.

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

/// Scope the original Codable parts to the lifetime of the displayed bubble.
/// They share storage with the loaded/just-written rows. AgentMessage alone
/// drops signatures, snapshots and statuses and cannot detect same-ID edits.
@MainActor
private final class ToolRowVersions {
    static let byBubble = NSMapTable<ChatMessage, ToolRowVersions>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    var parts: [String: [ContentPart]] = [:]
}

extension ChatMessage {
    @MainActor private var toolRows: ToolRowVersions {
        if let versions = ToolRowVersions.byBubble.object(forKey: self) { return versions }
        let versions = ToolRowVersions()
        ToolRowVersions.byBubble.setObject(versions, forKey: self)
        return versions
    }

    @MainActor var toolRowVersions: [String: [ContentPart]] {
        get { toolRows.parts }
        set { toolRows.parts = newValue }
    }

    @MainActor func recordToolRow(_ row: RawMessage) {
        historySourceIds.insert(row.id)
        toolRows.parts[row.id] = row.parts
    }
}

/// The in-memory suffix replacement and the identities needed to apply the
/// same cut to the stored parts (which also carry snapshots and signatures).
struct ToolRerunCut: Sendable {
    let entryIndex: Int
    let expectedTail: [String]
    let expectedParts: [String: [ContentPart]]
    let targetID: String
    let useIDs: [String]
    let resultIDs: Set<String>
    let kept: [AgentMessage]
}

extension AIChatViewModel {
    @discardableResult
    func retryFromMessage(_ messageId: UUID, replacementAttachments: [InputAttachment]? = nil,
                          expectedMessageID: String? = nil,
                          canCommit: (@Sendable () -> Bool)? = nil,
                          beforeLaunch: (@MainActor () -> Bool)? = nil) async -> Bool {
        settlePendingStop(before: "retryFromMessage")
        defer { if let replacementAttachments { Self.cleanupAttachmentFiles(replacementAttachments) } }
        guard !isProcessing, !isTruncatingForRetry, let sid = sessionId,
              let idx = messages.firstIndex(where: { $0.id == messageId }),
              messages[idx].role == .user, BotHandoffLedger.peerPromptKind(messages[idx].content) == nil else { return false }
        if messages[idx].awaitingHistoryEntry { return false }
        guard let tail = editTail(for: idx), expectedMessageID == nil || tail.first == expectedMessageID else {
            errorMessage = AppLocalized("Conversation changed. Select the message again.")
            return false
        }

        isTruncatingForRetry = true
        defer { isTruncatingForRetry = false }
        var replacement: (original: [ContentPart], updated: [ContentPart])?
        var prepared: (parts: [AgentContentPart], metas: [AttachmentMeta])?
        var stagedURLs: [URL] = []
        var committed = false
        defer { if !committed { for url in stagedURLs { try? FileManager.default.removeItem(at: url) } } }
        func isAttachmentMarker(_ value: String) -> Bool {
            (value.hasPrefix("<user-attached-files>\n  <file path=") && value.hasSuffix("</user-attached-files>"))
                || (value.hasPrefix("[attached image: /var/psyche/attachments/") && value.hasSuffix("]"))
                || (value.hasPrefix("[image omitted to save context") && value.contains("/var/psyche/attachments/") && value.hasSuffix("]"))
                || (value.hasPrefix("<system-reminder>Only ") && value.contains(" images are inlined above.") && value.hasSuffix("</system-reminder>"))
        }
        if let files = replacementAttachments, !files.isEmpty {
            let uploadsDir = Self.psycheUploadsDir(for: sid)
            guard let staged = await processAttachments(
                files, uploadsDir: uploadsDir, submittedAt: Date(),
                onFailure: { self.errorMessage = AppLocalized("Attachment unavailable") + " · " + $0 }
            ) else { return false }
            prepared = (staged.parts, staged.metas)
            stagedURLs = staged.copied
            guard let first = tail.first, let source = await ChatStore.shared.loadSingleMessage(id: first),
                  source.sessionId == sid, source.role == .user, !source.parts.isEmpty else { return false }
            let newParts = await Self.storedParts(for: AgentMessage(role: .user, parts: staged.parts), sessionId: sid)
            let retained = source.parts.filter { part in
                if case .text(let text) = part { return !isAttachmentMarker(text) }
                if case .mediaRef(let ref) = part { return PastePlaceholder.isPastedTextRef(ref) }
                return true
            }
            replacement = (source.parts, newParts + retained)
        }

        if case .failed = kernelStatus { return false }
        guard !Task.isCancelled, canCommit?() != false, !isProcessing, sessionId == sid,
              messages.indices.contains(idx), messages[idx].id == messageId, editTail(for: idx) == tail,
              expectedMessageID == nil || SessionLockStore.shared.permitsShortcut(sid) else { return false }
        committed = await ChatStore.shared.truncateForRetry(sessionId: sid, expectedTail: tail,
                                                            replacement: replacement, canCommit: canCommit)
        if !committed, canCommit?() == false { return false }
        guard committed, sessionId == sid, messages.indices.contains(idx), messages[idx].id == messageId else {
            errorMessage = AppLocalized("Conversation changed. Select the message again.")
            return false
        }
        turnStartedByRetry = true
        canResume = false
        userDidCancel = false
        delegationResultsMuted = false
        let keepUpTo = cutAtUserBubble(idx, keepBubble: true, site: "retryFromMessage").keptEntry ?? (agentHistory.count - 1)
        // [T-ios-retry-ui-clear] symmetric with retryFromToolBlock's paths —
        // force a top-level publish so the UI clears synchronously on this
        // tick. The vm.$messages sink already fires off-tick (main-queue
        // receive), so without this the stale cells linger one runloop.
        if !transitionSuspended { objectWillChange.send() }
        AppLogger(category: "RetryDiag").info("[RetryDiag] retryFromMessage truncated userIdx=\(idx) messagesCount=\(self.messages.count)")

        // Replace attachments in the last user message of agentHistory if new ones are provided
        if let (newParts, newMetas) = prepared {
            if !agentHistory.isEmpty {
                var lastEntry = agentHistory[keepUpTo]
                let filteredParts = lastEntry.parts.filter { part in
                    if case .text(let t) = part, isAttachmentMarker(t) { return false }
                    if case .imageData = part { return false }
                    return true
                }
                lastEntry.parts = newParts + filteredParts
                agentHistory[keepUpTo] = lastEntry
            }

            // Update the ChatMessage's attachments for display
            let pastes = messages[idx].attachments.filter { $0.pastedId != nil }
            messages[idx].attachments = newMetas + pastes
            // [T-ios-user-attach-mount-invalidate] FOURTH mount site. Unlike the
            // send/drain sites this one has no two-phase race — it rewrites the
            // attachments of an EXISTING message — but that is precisely why it
            // needs the pair: the cell has certainly measured and cached a
            // height by now, and swapping the tile set is an in-place height
            // change on an item whose identity does not move, so the cached
            // value would be served until something else forced a relayout.
            if !newMetas.isEmpty {
                NotificationCenter.default.post(name: .psycheUserAttachmentsMounted,
                                                object: messages[idx].id)
            }
        }

        // Trim persisted messages to match.
        // Phase B: agentHistory is no longer mutated by compact, so keepCount is valid.
        rebuildToolSnapshotsFromMessages()
        // A committed cut must still reach the UI. Admit the scheduled turn
        // and bind its identity on the main actor before starting its task.
        guard beforeLaunch?() != false else { return false }
        launchRerunAgentLoop(label: "retryFromMessage")
        return true
    }

    /// [T-ios-delete-from-message] Delete a user message and everything after
    /// it, from the UI, the model-facing history, and the DB.
    ///
    /// Deliberately built as `retryFromMessage` minus the rerun, plus one row:
    /// deleting an arbitrary message would leave `tool_use` blocks without
    /// their `tool_result` (a hard 400 from every provider on the next turn),
    /// so the only safe cut is a SUFFIX cut. Reusing the retry rule gives that
    /// for free — it anchors on user BUBBLES in `agentHistory`
    /// (`isUserBubbleEntry` skips synthetic tool_result user-role entries), so
    /// the boundary always lands on a completed turn and can never split a
    /// tool_use/tool_result pair.
    ///
    /// The one difference from retry: the anchor user message is removed too
    /// (`keepUpTo - 1`), so the surviving history ends on the PREVIOUS
    /// assistant turn — still a valid, self-consistent context.
    func deleteFromMessage(_ messageId: UUID) {
        settlePendingStop(before: "deleteFromMessage")  // [T-stop-cleanup-before-new-turn]
        guard !isProcessing, !isTruncatingForRetry else { return }
        // Same truncation guard as retry: a deferred iCloud-sync reload landing
        // mid-truncation would rebuild `messages` from a stale DB snapshot and
        // resurrect the rows we are deleting. Unlike retry there is no
        // `isProcessing = true` afterwards to keep suppressing reloads, so this
        // flag must stay set until the DB delete has actually committed.
        isTruncatingForRetry = true
        canResume = false
        userDidCancel = false
        delegationResultsMuted = false
        guard let idx = messages.firstIndex(where: { $0.id == messageId }),
              messages[idx].role == .user else {
            isTruncatingForRetry = false
            return
        }

        let messagesBefore = messages.count

        // Remove the selected user message AND everything after it — from the
        // first bubble of its merged group, with its entry. Shared locator
        // with retry and edit — see locateUserBubble. An unlinked bubble falls
        // back to the ordinal rule and, if even that finds nothing, fails OPEN
        // (keeps the full history) as before: the UI + DB still truncate, so
        // the worst case is an over-long context, not a corrupt one.
        cutAtUserBubble(idx, keepBubble: false, site: "deleteFromMessage")
        let deletedCount = messagesBefore - messages.count
        // [T-ios-retry-ui-clear] Force a top-level publish so the cells clear on
        // this tick; the $messages sink alone fires off-tick.
        if !transitionSuspended { objectWillChange.send() }

        logger.info("[DeleteDiag] deleteFromMessage idx=\(idx) deleted=\(deletedCount) messagesLeft=\(self.messages.count) historyLeft=\(self.agentHistory.count)")

        let persistedKeepCount = agentHistory.count
        if let sessionId {
            Task { @MainActor [weak self] in
                await ChatStore.shared.deleteMessagesAfter(sessionId: sessionId, keepCount: persistedKeepCount)
                self?.isTruncatingForRetry = false
            }
        } else {
            isTruncatingForRetry = false
        }

        rebuildToolSnapshotsFromMessages()
    }

    /// Rebuild `toolSnapshots` to only those still referenced by a tool_use
    /// block in the (post-truncation) messages list. Shared by the user-
    /// message retry path and the tool-block re-run path.
    func rebuildToolSnapshotsFromMessages() {
        toolSnapshots = messages
            .filter { $0.role == .assistant }
            .flatMap { msg in
                msg.blocks.compactMap { block -> ToolSnapshotItem? in
                    guard let tuId = block.toolUseId else { return nil }
                    return toolSnapshots.first(where: { $0.id == tuId })
                }
            }
    }

    /// Shared re-run tail used by retryFromMessage and retryFromToolBlock:
    /// reset transient UI state, flip isProcessing, boot the kernel, and
    /// launch the agent loop on `currentTask`. Caller must have already
    /// truncated messages / agentHistory / persisted rows to the desired
    /// re-entry point. [T-ios-rerun-from-tool-block-position]
    ///
    /// `resumeAt`/`resumeBlocks`: when the truncated tail still ends in an
    /// assistant message that the new generation should CONTINUE (the
    /// block-boundary re-run keeps the surviving earlier blocks of that
    /// turn), pass its index + surviving block count so runAgentLoop reuses
    /// it instead of appending a fresh assistant message — otherwise the UI
    /// shows two consecutive assistant headers (the trimmed turn + the new
    /// stream). The user-message retry path leaves `messages.last` as the
    /// user message and passes nil, so a fresh assistant is appended as
    /// before. [T-ios-retry-double-header]
    ///
    /// Immediate thinking UI [T-ios-retry-thinking-ui]: the agent loop's own
    /// assistant-message creation runs inside the async Task (after kernel
    /// boot + concurrency gate), so without preparing UI here the user sees
    /// no feedback for hundreds of ms after pressing "Retry" / "Re-run From
    /// Here". Synchronously prepare the message that the TypingIndicator
    /// keys off:
    ///   * resumeAt == nil → append a placeholder assistant ChatMessage and
    ///     set `isAwaitingModelResponse = true`. runAgentLoop is then
    ///     instructed to RESUME into that placeholder (resumingAt =
    ///     placeholderIdx, committedBlocks = 0) so it does NOT append a
    ///     second assistant message and we don't double-create.
    ///   * resumeAt != nil → caller already has a surviving assistant turn
    ///     they want to continue (sub-message cut); just flip its
    ///     `isAwaitingModelResponse = true` so the typing indicator shows on
    ///     it until the new content starts streaming.
    /// TypingIndicator's gate is
    /// `isLast && vm.isProcessing && (!hasVisibleContent || isAwaiting…)`
    /// — covered for both cases since `isProcessing = true` is set below and
    /// `messages.last` is the prepared assistant in each case.
    private func launchRerunAgentLoop(label: String, resumeAt: Int? = nil, resumeBlocks: Int? = nil) {
        AppLogger(category: "RetryDiag").info("[RetryDiag] launchRerunAgentLoop called label=\(label) resumeAt=\(resumeAt.map(String.init) ?? "nil") resumeBlocks=\(resumeBlocks.map(String.init) ?? "nil") messagesCount=\(self.messages.count)")
        errorMessage = nil
        // Clear interrupt badge on the last assistant message if present
        if let lastAssistant = messages.last(where: { $0.role == .assistant }) {
            lastAssistant.streamInterruptCount = 0
        }

        // Immediate thinking-state prep (see doc comment above).
        let effectiveResumeAt: Int?
        let effectiveResumeBlocks: Int?
        if let r = resumeAt {
            let inBounds = r < messages.count
            let isAsst = inBounds && messages[r].role == .assistant
            if inBounds, isAsst {
                messages[r].isAwaitingModelResponse = true
            } else {
                // [RetryDiag] resumeAt points outside the array or at a non-
                // assistant row — an off-by-one in the caller's index math. The
                // loop will still try to resume at r; surface it loudly.
                AppLogger(category: "RetryDiag").warning("[RetryDiag] launchRerunAgentLoop SUSPECT resumeAt=\(r) inBounds=\(inBounds) isAssistant=\(isAsst) messagesCount=\(self.messages.count) — index may be off-by-one")
            }
            effectiveResumeAt = r
            effectiveResumeBlocks = resumeBlocks
        } else {
            // Append placeholder assistant so the typing indicator can latch
            // on instantly; tell runAgentLoop to resume into it.
            let placeholder = ChatMessage(role: .assistant, content: "", blocks: [])
            placeholder.isAwaitingModelResponse = true
            messages.append(placeholder)
            effectiveResumeAt = messages.count - 1
            effectiveResumeBlocks = 0
        }

        isProcessing = true
        forceScrollToBottom.send()

        ensureKernelBooted()
        beginBackgroundProcessing()

        let generation = activeTurnGeneration
        currentTask = Task { [weak self] in
            guard let self, self.ownsTurn(generation) else { return }

            while self.kernelStatus == .booting {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard self.ownsTurn(generation) else { return }
            }
            if case .failed(let msg) = self.kernelStatus {
                self.errorMessage = "Kernel not available: \(msg)"
                self.playCompletionHaptic()
                self.isProcessing = false
                self.endBackgroundProcessing()
                return
            }

            // Concurrency gate: wait for a processing slot
            let retryFromSid = self.sessionId ?? "unknown"
            guard let slotLease = await self.acquireSessionSlot(retryFromSid) else { return }
            defer { SessionConcurrencyManager.shared.release(slotLease) }

            do {
                try await self.runAgentLoop(resumingAt: effectiveResumeAt, committedBlocks: effectiveResumeBlocks)
            } catch is CancellationError {
                guard self.ownsTurn(generation) else { return }
                logger.info("Agent loop cancelled (\(label))")
                self.finishStoppedTurn()
            } catch {
                guard self.ownsTurn(generation) else { return }
                let rawDesc = String(describing: error)
                logger.error("Agent loop error (\(label)): \(rawDesc)")
                if let llmErr = error as? LLMError {
                    logger.error("Agent loop LLMError detail: \(llmErr.errorDescription ?? "nil")")
                }
                if self.turnWasStopped {   // [T-stop-queued-cancel-error]
                    self.finishStoppedTurn()
                } else {
                    let displayDesc = Self.friendlyErrorMessage(Self.readableErrorDescription(error))
                    // [T-ios-retry-tool-blocks-invisible / T-stream-empty-banner-trace]
                    // Resolve the streaming assistant by the last ASSISTANT row,
                    // not messages.last. A queued .user message (enqueuePrompt
                    // appends one mid-tool) sits AFTER the candidate, so
                    // messages.last would be that user row — the error then fell
                    // through to the top red banner (vm.errorMessage) instead of
                    // attaching to the assistant bubble. Same root cause as the
                    // Stop-loses-content fix.
                    if let last = self.messages.last(where: { $0.role == .assistant }) {
                        last.error = displayDesc
                        Task { await self.persistErrorInfo(displayDesc) }  // [T-error-persist-ios]
                        last.blocks.removeAll { $0.kind == .text && $0.content.isEmpty }
                        for block in last.blocks {
                            if case .streaming = block.toolStatus { block.toolStatus = .cancelled }
                            else if case .running = block.toolStatus { block.toolStatus = .cancelled }
                        }
                    } else {
                        self.reportTurnFailure(displayDesc)   // [T-ios-error-banner-lost]
                    }
                }
            }
            if self.ownsTurn(generation) && self.userDidCancel { self.handleUserCancelledCleanup() }
            // [T-stop-with-queue-render-desync] See send(): Stop's cancel() owns
            // state teardown; a superseded task must not drain or flip isProcessing.
            guard self.ownsTurn(generation) else {
                logger.info("🔄SESSION [vm=\(self.vmInstanceId)] \(label) epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }
            await self.drainQueuedPrompts()
            guard self.ownsTurn(generation) else { return }
            logger.info("🔄SESSION [vm=\(self.vmInstanceId)] \(label) DONE session=\(self.sessionId ?? "nil")")
            self.playCompletionHaptic()
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// One bubble may span several assistant/result pairs. Only split the
    /// pair containing the selected call, never borrow a result from another turn.
    static func toolRerunCut(history: [AgentMessage], bubble: ChatMessage, blockIndex: Int,
                             targetID: String) -> ToolRerunCut? {
        let sources = bubble.historySourceIds
        var anchor: (entry: Int, part: Int)?
        for (index, message) in history.enumerated() where message.role == .assistant {
            guard let row = message.dbMessageId, sources.contains(row) else { continue }
            for (offset, part) in message.parts.enumerated() {
                guard case .toolUse(let id, _, _, _) = part, id == targetID else { continue }
                guard anchor == nil else { return nil } // ambiguous reused id
                anchor = (index, offset)
            }
        }
        guard let anchor else { return nil }
        let tail = history[anchor.entry...].compactMap(\.dbMessageId)
        var assistant = history[anchor.entry]
        assistant.parts.removeSubrange(anchor.part...)
        var kept = assistant.parts.isEmpty ? [] : [assistant]
        let useIDs = assistant.parts.compactMap { part -> String? in
            guard case .toolUse(let id, _, _, _) = part else { return nil }
            return id
        }
        // A bubble can merge many turns. Include their calls when comparing
        // the complete visible prefix, including before a first-block retry.
        let earlier = history[..<anchor.entry].flatMap { message -> [String] in
            guard message.role == .assistant, let id = message.dbMessageId, sources.contains(id) else { return [] }
            return message.parts.compactMap { part in
                if case .toolUse(let id, _, _, _) = part { return id }
                return nil
            }
        }
        guard bubble.blocks[..<blockIndex].compactMap(\.toolUseId) == earlier + useIDs else { return nil }
        var remaining = Set(useIDs.map(Self.pairingKey))
        guard remaining.count == useIDs.count, !remaining.contains(Self.pairingKey(targetID)) else { return nil }
        var resultIDs = Set<String>()
        if !remaining.isEmpty {
            let next = anchor.entry + 1
            guard history.indices.contains(next), history[next].role == .user,
                  history[next].dbMessageId != nil else { return nil }
            var results = history[next]
            results.parts = results.parts.filter { part in
                guard case .toolResult(let id, _, _, _, _, _, _, _, _) = part,
                      remaining.remove(Self.pairingKey(id)) != nil else { return false }
                resultIDs.insert(id)
                return true
            }
            // Missing results are a stale/incomplete transcript. Leave it intact.
            guard remaining.isEmpty else { return nil }
            kept.append(results)
        }
        // Earlier rounds stay visible in this same bubble. Their original
        // payloads must still match the DB even though we won't rewrite them.
        let retained = sources.subtracting(tail)
        let protectedIDs = retained.union(tail.prefix(resultIDs.isEmpty ? 1 : 2))
        let versions = bubble.toolRowVersions
        var expectedParts: [String: [ContentPart]] = [:]
        for id in protectedIDs {
            guard let parts = versions[id] else { return nil }
            expectedParts[id] = parts
        }
        return ToolRerunCut(entryIndex: anchor.entry, expectedTail: tail, expectedParts: expectedParts,
                            targetID: targetID, useIDs: useIDs, resultIDs: resultIDs, kept: kept)
    }

    /// [T-ios-rerun-from-tool-block-position] Re-run the agent loop from the
    /// point a specific tool_use was about to be issued. Block-boundary cut:
    /// keep the blocks BEFORE the target tool_use in its assistant turn, drop
    /// the target block + later blocks in that turn + all later messages, then
    /// re-run so the model re-decides from that point.
    ///
    /// Anchor is the block's `toolUseId` (stable, unique) — NOT positional
    /// counting — so streaming / multi-entry-per-UI-message alignment can't
    /// drift.
    ///
    /// Degenerate case: if the target is the FIRST block of its assistant
    /// message and nothing precedes it in that turn, this is equivalent to
    /// truncating at the preceding user message — delegate to
    /// retryFromMessage(precedingUser) and skip the sub-message rewrite.
    func retryFromToolBlock(blockId: UUID) {
        settlePendingStop(before: "retryFromToolBlock")  // [T-stop-cleanup-before-new-turn]
        guard !isProcessing, !isTruncatingForRetry, let sid = sessionId else { return }

        // Locate the assistant UI message + the target block's index within it.
        guard let asstMsgIdx = messages.firstIndex(where: { m in
            m.role == .assistant && m.blocks.contains(where: { $0.id == blockId })
        }) else { return }
        guard !ReplyTimeline.isPeerAssignment(messages[...asstMsgIdx]) else { return }
        let asstMsg = messages[asstMsgIdx]
        guard let blockIdx = asstMsg.blocks.firstIndex(where: { $0.id == blockId }) else { return }
        guard let targetToolUseId = asstMsg.blocks[blockIdx].toolUseId, !targetToolUseId.isEmpty else {
            // Not a tool block — nothing to anchor on.
            return
        }

        guard let cut = Self.toolRerunCut(history: agentHistory, bubble: asstMsg,
                                          blockIndex: blockIdx, targetID: targetToolUseId) else {
            errorMessage = AppLocalized("Conversation changed. Select the message again.")
            return
        }
        let visiblePrefix = asstMsg.blocks[..<blockIdx].compactMap(\.toolUseId)
        // Degenerate: target is the first block and no real content precedes it
        // in this turn → fall back to the preceding-user-message truncation.
        let hasPrecedingContent = asstMsg.blocks[..<blockIdx].contains { blk in
            switch blk.kind {
            case .text: return !blk.content.isEmpty
            default: return true  // any earlier tool/info block counts
            }
        }
        if !hasPrecedingContent,
           let user = messages[..<asstMsgIdx].last(where: { $0.role == .user }) {
            let id = user.id
            Task { await self.retryFromMessage(id) }
            return
        }

        isTruncatingForRetry = true
        Task {
            defer { isTruncatingForRetry = false }
            @MainActor func stillCurrent() -> Bool {
                sessionId == sid && !isProcessing && messages.indices.contains(asstMsgIdx)
                    && messages[asstMsgIdx] === asstMsg && asstMsg.blocks.indices.contains(blockIdx)
                    && asstMsg.blocks[blockIdx].id == blockId && agentHistory.indices.contains(cut.entryIndex)
                    && asstMsg.blocks[..<blockIdx].compactMap(\.toolUseId) == visiblePrefix
                    && agentHistory[cut.entryIndex...].compactMap(\.dbMessageId) == cut.expectedTail
                    && cut.expectedParts.allSatisfy { asstMsg.toolRowVersions[$0.key] == $0.value }
            }
            guard stillCurrent(),
                  let stats = await ChatStore.shared.truncateForToolRetry(sessionId: sid, cut: cut),
                  stillCurrent() else {
                if sessionId == sid { errorMessage = AppLocalized("Conversation changed. Select the message again.") }
                return
            }

            // Publish only after COMMIT, with no suspension between updating the
            // model-facing history, the merged bubble and starting the new turn.
            lastKnownDbCount = stats.count
            lastKnownDbSortOrder = stats.maxSortOrder
            agentHistory.replaceSubrange(cut.entryIndex..., with: cut.kept)
            if hasPrecedingContent {
                asstMsg.blocks.removeSubrange(blockIdx...)
                asstMsg.historySourceIds.subtract(cut.expectedTail)
                var versions = asstMsg.toolRowVersions
                for id in cut.expectedTail { versions.removeValue(forKey: id) }
                versions.merge(stats.savedParts) { _, saved in saved }
                asstMsg.toolRowVersions = versions
                asstMsg.historySourceIds.formUnion(cut.kept.compactMap(\.dbMessageId))
                asstMsg.lastSourceSortOrder = stats.maxSortOrder
                asstMsg.error = nil
                messages.removeSubrange((asstMsgIdx + 1)...)
            } else {
                // A session may start with an assistant greeting, without a user row.
                messages.removeSubrange(asstMsgIdx...)
            }
            canResume = false
            userDidCancel = false
            delegationResultsMuted = false
            rebuildToolSnapshotsFromMessages()
            if !transitionSuspended { objectWillChange.send() }
            retrySnapshotReloadSignal.send()
            launchRerunAgentLoop(label: "retryFromToolBlock",
                                 resumeAt: hasPrecedingContent ? asstMsgIdx : nil,
                                 resumeBlocks: hasPrecedingContent ? blockIdx : nil)
        }
    }
}
