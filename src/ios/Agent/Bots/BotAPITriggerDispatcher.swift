// Call the synchronous Bot API router off the main thread. Dispatch waits
// for MainActor work and would deadlock if it blocked that actor.
// Reserve the thread before starting a turn and report approval waits to
// polling clients. Treat request text as untrusted prompt content and keep
// staged images alive until the queued turn finishes, then remove them.

import Foundation

final class BotAPITriggerDispatcher: @unchecked Sendable {
    static let defaultReadyTimeout: TimeInterval = 15
    static let completedTTL: TimeInterval = BotAPIThreadStore.completedTTL
    static let activeTTL: TimeInterval = BotAPIThreadStore.activeTTL
    static let maxTrackedThreads = BotAPIThreadStore.maxTrackedThreads

    private struct ThreadKey: Hashable, Codable, Sendable {
        let botId: String
        let threadId: String
    }

    // Keep threads.json backwards compatible. The router's unique delivery ID
    // is embedded in the persisted prompt, including when the VM queues it.
    // A nil ID records an interruption so a later cache refresh (or relaunch)
    // cannot turn the preceding answer into a successful poll.
    private struct RecoveryAnchor: Codable, Equatable {
        let deliveryId: String?
        let updatedAt: Date
    }

    private struct SessionCacheEntry {
        let botId: String
        let threadId: String
        var reply: String?
        var updatedAt: Date?
        var isRunning: Bool
        var fetchedAt: Date
    }

    private let lock = NSLock()
    private let store: BotAPIThreadStore
    private var recovery: [ThreadKey: RecoveryAnchor] = [:]
    private let now: @Sendable () -> Date
    private let readyTimeout: TimeInterval

    /// Turns being driven by this dispatcher instance, including the phase
    /// while a turn is waiting for approval.
    private var inFlight: [ThreadKey: String] = [:]
    /// Persisted working/needsApproval records loaded from disk whose live
    /// status has not been verified against ChatStore/runtime yet.
    private var pendingValidation: Set<ThreadKey> = []
    /// Last known ChatStore snapshot for Bot sessions (UI-created sessions and
    /// dispatcher turns alike), readable synchronously by `threadStatus`.
    private var sessionCache: [ThreadKey: SessionCacheEntry] = [:]
    private var validatingKeys: Set<ThreadKey> = []
    private var refreshingThreadIds: Set<String> = []
    private var pendingRefreshThreadIds: Set<String> = []
    private var notificationObservers: [NSObjectProtocol] = []

    init(
        now: @escaping @Sendable () -> Date = { Date() },
        readyTimeout: TimeInterval = BotAPITriggerDispatcher.defaultReadyTimeout,
        store: BotAPIThreadStore? = nil
    ) {
        self.now = now
        self.readyTimeout = readyTimeout
        let resolvedStore = store ?? BotAPIThreadStore(now: now)
        self.store = resolvedStore
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        if let data = try? Data(contentsOf: resolvedStore.fileURL.appendingPathExtension("recovery")),
           let anchors = try? decoder.decode([ThreadKey: RecoveryAnchor].self, from: data) {
            let cutoff = now().addingTimeInterval(-Self.completedTTL)
            recovery = anchors.filter { $0.value.updatedAt >= cutoff }
        }

        // A persisted working/needsApproval record is only a hint after launch:
        // verify it against the live runtime/ChatStore before reporting it, so
        // a turn that died with the previous process never stays stuck.
        var staleKeys: Set<ThreadKey> = []
        for record in resolvedStore.allRecords() where record.state.isActive {
            staleKeys.insert(ThreadKey(botId: record.botId, threadId: record.threadId))
        }
        self.pendingValidation = staleKeys

        installSessionObservers()

        Task { @MainActor [weak self] in
            await self?.warmSessionCache()
        }
    }

    deinit {
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func installSessionObservers() {
        let center = NotificationCenter.default
        let handler: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let threadId = notification.object as? String, !threadId.isEmpty else { return }
            self?.scheduleSessionRefresh(threadId: threadId)
        }
        let deletionHandler: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let ids = notification.userInfo?["ids"] as? [String] else { return }
            for id in ids where !id.isEmpty {
                self?.scheduleSessionRefresh(threadId: id)
            }
        }
        notificationObservers = [
            center.addObserver(forName: .sessionDidCreate, object: nil, queue: nil, using: handler),
            center.addObserver(forName: .sessionDidUpdate, object: nil, queue: nil, using: handler),
            center.addObserver(forName: .sessionAgentLoopDidEnd, object: nil, queue: nil, using: handler),
            center.addObserver(forName: .sessionsDeletedElsewhere, object: nil, queue: nil, using: deletionHandler)
        ]
    }

    // MARK: - BotThreadStatusProvider

    /// Looks up the latest known state for a Bot thread. Returns nil for
    /// unknown or expired threads (the router maps that to 404).
    ///
    /// Reads only the lock-protected record store and session cache so the
    /// synchronous HTTP polling path never touches the MainActor. Cache misses
    /// schedule a ChatStore refresh on the MainActor; persisted `.completed`
    /// records answer immediately even before the cache is warm.
    func threadStatus(botId: String, threadId: String) -> BotThreadState? {
        guard !botId.isEmpty, !threadId.isEmpty else { return nil }
        let key = ThreadKey(botId: botId, threadId: threadId)
        let trackerActive = SessionActivityTracker.isActiveThreadSafe(threadId)
        let currentTime = now()
        var validationToSchedule: ThreadKey?
        var refreshThread = false
        var outcome: BotThreadState?

        lock.lock()
        let inFlightNow = inFlight[key] != nil
        if let anchor = recovery[key], !inFlightNow,
           currentTime.timeIntervalSince(anchor.updatedAt) > Self.completedTTL {
            recovery.removeValue(forKey: key)
        }
        let cached = sessionCache[key]
        let record = store.record(botId: botId, threadId: threadId)

        if let record {
            switch record.state {
            case .completed(let reply):
                if inFlightNow {
                    outcome = .working
                } else if trackerActive || cached?.isRunning == true {
                    // A new turn is running in this session; the persisted
                    // completed reply is stale until the loop ends.
                    refreshThread = true
                    outcome = .working
                } else if let cached {
                    // ChatStore is authoritative for the latest visible reply
                    // once the cache is warm (UI follow-ups do not pass through
                    // the dispatcher). Fall back to the persisted reply when
                    // the session has no assistant text cached yet.
                    let visible = cached.reply ?? reply
                    if !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        outcome = .completed(reply: visible)
                    }
                    if currentTime.timeIntervalSince(cached.fetchedAt) > 5 {
                        refreshThread = true
                    }
                } else if !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    outcome = .completed(reply: reply)
                }
            case .working:
                if inFlightNow || trackerActive {
                    outcome = .working
                } else if pendingValidation.contains(key) {
                    // Stale-on-launch record: convert from ChatStore instead of
                    // reporting a turn that is no longer running.
                    validationToSchedule = key
                } else if let cached, cached.isRunning {
                    outcome = .working
                    refreshThread = true
                } else {
                    pendingValidation.insert(key)
                    validationToSchedule = key
                }
            case .needsApproval:
                if inFlightNow {
                    outcome = .needsApproval
                } else if trackerActive {
                    outcome = .working
                } else if pendingValidation.contains(key) {
                    validationToSchedule = key
                } else if let cached, cached.isRunning {
                    outcome = .needsApproval
                    refreshThread = true
                } else {
                    pendingValidation.insert(key)
                    validationToSchedule = key
                }
            }
        }

        // A pending validation or interruption must never fall through to
        // the UI-session cache, even between two asynchronous store reads.
        if record == nil, inFlightNow {
            outcome = .working
        } else if record == nil, recovery[key]?.deliveryId == nil {
            if let cached {
                let running = inFlightNow || trackerActive || cached.isRunning
                if running {
                    outcome = .working
                } else if let reply = cached.reply {
                    outcome = .completed(reply: reply)
                }
                if !inFlightNow && !trackerActive {
                    let age = currentTime.timeIntervalSince(cached.fetchedAt)
                    if cached.isRunning || age > 5 {
                        refreshThread = true
                    }
                }
            } else if !inFlightNow && !trackerActive {
                // No cache yet (cold launch or UI-created thread not observed
                // yet): ask the MainActor to load/verify it from ChatStore.
                refreshThread = true
            }
        }
        lock.unlock()

        if let validationToSchedule {
            scheduleValidationIfNeeded(for: validationToSchedule)
        }
        if refreshThread {
            scheduleSessionRefresh(threadId: threadId)
        }
        return outcome
    }

    // MARK: - BotTriggerDispatcher

    /// Synchronous bridge. Blocks the calling non-main thread until the turn
    /// is prepared, then waits up to `dispatch.waitMilliseconds` for the reply
    /// or an approval request.
    func dispatch(_ dispatch: BotTriggerDispatch) -> BotTriggerOutcome {
        let waiter = TurnWaiter()
        Task { @MainActor [weak self] in
            await self?.perform(dispatch, waiter: waiter)
        }

        // Phase 1: resolve bot + thread and reserve the thread.
        guard let ready = waiter.waitReady(timeout: readyTimeout) else {
            return .failed(reason: "Timed out preparing Bot turn")
        }
        if !ready.willComplete {
            return ready.outcome
        }
        guard case .working(let threadId) = ready.outcome else {
            return ready.outcome
        }

        // Phase 2: the turn is running on the MainActor. Wait for it only if
        // the caller asked for a synchronous reply.
        let waitMs = max(0, dispatch.waitMilliseconds)
        if waitMs == 0 {
            return .working(threadId: threadId)
        }
        let deadline = Date().addingTimeInterval(Double(waitMs) / 1000)
        let remaining = max(0, deadline.timeIntervalSinceNow)
        if let done = waiter.waitDone(timeout: remaining) {
            return done
        }
        return .working(threadId: threadId)
    }

    // MARK: - MainActor work

    @MainActor
    private func perform(_ dispatch: BotTriggerDispatch, waiter: TurnWaiter) async {
        guard let profile = await resolveBot(id: dispatch.botId) else {
            _ = waiter.resolveReady(.failed(reason: "Bot not found"), willComplete: false)
            return
        }

        let thread: ChatSession
        if let requestedThreadId = dispatch.threadId, !requestedThreadId.isEmpty {
            guard let existing = await ChatStore.shared.getSession(requestedThreadId),
                  existing.botId == profile.id, existing.source == "bot", !existing.isArchivedBotSegment,
                  profile.activeSessionId == existing.id else {
                _ = waiter.resolveReady(.failed(reason: "Unknown thread"), willComplete: false)
                return
            }
            thread = existing
        } else {
            guard let active = await BotStore.shared.openOrCreateActiveSession(for: profile.id) else {
                _ = waiter.resolveReady(.failed(reason: "No session available"), willComplete: false)
                return
            }
            thread = active
        }

        if waiter.isAbandoned {
            return
        }

        // Stage the inbound image before reserving the thread: an invalid
        // payload fails without leaving a working record behind. The file stays
        // on disk for the whole turn (including any queued wait) and is removed
        // once this function exits on every path.
        var stagedImageURL: URL?
        if let image = dispatch.image {
            switch BotAPIImageStaging.stage(image, botId: profile.id) {
            case .failure(let error):
                _ = waiter.resolveReady(.failed(reason: "invalid_image: \(error)"), willComplete: false)
                return
            case .success(let url):
                stagedImageURL = url
            }
        }
        defer {
            if let stagedImageURL {
                BotAPIImageStaging.cleanup(stagedImageURL)
            }
        }

        let key = ThreadKey(botId: profile.id, threadId: thread.id)
        if let busy = reserveTurn(key: key, deliveryId: dispatch.deliveryId) {
            // Another turn is already running (or awaiting approval) on this
            // thread: report its state instead of starting a second turn.
            _ = waiter.resolveReady(busy, willComplete: false)
            return
        }

        let runtime = LocalSwiftBotRuntime.shared

        // `dispatch.prompt` was built by BotAPIRouter via BotAPIPrompt.prompt,
        // which fences the untrusted message against overriding system rules.
        let request = BotTurnRequest(
            botId: profile.id,
            sessionId: thread.id,
            prompt: dispatch.prompt,
            initiator: .person,
            attachments: stagedImageURL.map { [$0] } ?? []
        )
        let stream = BotAPIApprovalScope.$endpointID.withValue(dispatch.endpointId) {
            runtime.sendTurn(request)
        }
        let accepted = waiter.resolveReady(.working(threadId: thread.id), willComplete: true)
        guard accepted else {
            // Caller gave up while we were preparing: do not run a turn whose
            // result nobody will read.
            runtime.cancel(sessionId: thread.id)
            _ = lock.withLock { interruptTurnLocked(key: key, deliveryId: dispatch.deliveryId, reason: "Timed out preparing Bot turn") }
            return
        }

        // Bridge the Bot approval gate into the thread record and the waiting
        // HTTP call. While a tool waits for a human decision the runtime stream
        // produces no events, so poll the MainActor-owned pending list and flip
        // the thread between working and needsApproval as it changes.
        let sessionId = thread.id
        let approvalMonitor = Task { @MainActor [weak self] in
            var wasPending = false
            while !Task.isCancelled {
                let pending = !BotApprovalCenter.shared.pendingApprovals(inSession: sessionId).isEmpty
                if pending != wasPending {
                    wasPending = pending
                    guard let self else { return }
                    if pending {
                        self.markNeedsApproval(key: key, deliveryId: dispatch.deliveryId)
                        waiter.resolveDone(.needsApproval(threadId: sessionId))
                    } else {
                        self.resumeWorking(key: key, deliveryId: dispatch.deliveryId)
                    }
                }
                do {
                    try await Task.sleep(nanoseconds: 200_000_000)
                } catch {
                    break
                }
            }
        }

        var finalText: String?
        var failureReason: String?
        for await event in stream {
            switch event {
            case .completed(let text):
                finalText = text
            case .failed(let message):
                failureReason = message
            case .cancelled:
                if failureReason == nil {
                    failureReason = "Turn cancelled"
                }
            case .started, .textDelta, .toolActivity:
                break
            }
        }
        approvalMonitor.cancel()

        if failureReason == nil, let finalText, !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            waiter.resolveDone(completeTurn(key: key, deliveryId: dispatch.deliveryId, reply: finalText))
        } else {
            let reason = failureReason ?? "Bot did not return a reply"
            let failure = lock.withLock { interruptTurnLocked(key: key, deliveryId: dispatch.deliveryId, reason: reason) }
            waiter.resolveDone(failure)
        }
    }

    @MainActor
    private func resolveBot(id: String) async -> BotProfile? {
        if let cached = BotStore.shared.bot(id: id) {
            return cached
        }
        if let fromChat = await ChatStore.shared.getBot(id) {
            return fromChat
        }
        await BotStore.shared.reload()
        if let reloaded = BotStore.shared.bot(id: id) {
            return reloaded
        }
        return await ChatStore.shared.getBot(id)
    }

    // MARK: - ChatStore session fallback / warm cache

    /// Populates the fallback cache for every Bot session in ChatStore and
    /// verifies any persisted active records left over from a previous launch.
    @MainActor
    private func warmSessionCache() async {
        let sessions = await ChatStore.shared.listSessions().filter {
            $0.botId != nil && $0.source == "bot" && !$0.isArchivedBotSegment
        }
        for session in sessions {
            await applySessionSnapshot(session)
        }

        lock.lock()
        let knownKeys = Set(sessions.compactMap { session -> ThreadKey? in
            guard let botId = session.botId, !botId.isEmpty else { return nil }
            return ThreadKey(botId: botId, threadId: session.id)
        })
        let obsoleteKeys = sessionCache.keys.filter { !knownKeys.contains($0) }
        for key in obsoleteKeys {
            sessionCache.removeValue(forKey: key)
        }
        let keysToValidate = Array(pendingValidation)
        lock.unlock()

        for key in keysToValidate {
            scheduleValidationIfNeeded(for: key)
        }
    }

    /// Warm-up, notifications and polling all resolve stale turns here.
    @MainActor
    private func validateStaleRecord(_ key: ThreadKey) async {
        defer {
            lock.lock()
            validatingKeys.remove(key)
            lock.unlock()
        }

        guard !isSessionRunningOnMain(botId: key.botId, threadId: key.threadId),
              let record = store.record(botId: key.botId, threadId: key.threadId),
              record.state.isActive else { return }
        let anchor = lock.withLock { recovery[key] }

        let session = await ChatStore.shared.getSession(key.threadId)
        let reply: String?
        if let session, session.botId == key.botId, session.source == "bot", !session.isArchivedBotSegment,
           let anchor, anchor.updatedAt == record.updatedAt, let deliveryId = anchor.deliveryId {
            reply = await ChatStore.shared.latestBotReply(sessionId: session.id, deliveryId: deliveryId)
        } else {
            // Legacy record or a crash between the two atomic file writes.
            reply = nil
        }

        guard !isSessionRunningOnMain(botId: key.botId, threadId: key.threadId) else { return }
        lock.withLock {
            // A newer reservation can also have finished during either await.
            guard inFlight[key] == nil, pendingValidation.contains(key),
                  recovery[key] == anchor,
                  store.record(botId: key.botId, threadId: key.threadId) == record else { return }
            if let reply, let deliveryId = anchor?.deliveryId {
                completeTurnLocked(key: key, deliveryId: deliveryId, reply: reply)
            } else {
                interruptTurnLocked(key: key, deliveryId: anchor?.deliveryId, reason: "Bot turn interrupted before a final reply was saved")
            }
        }
    }

    private func scheduleValidationIfNeeded(for key: ThreadKey) {
        lock.lock()
        guard pendingValidation.contains(key),
              inFlight[key] == nil,
              !validatingKeys.contains(key) else {
            lock.unlock()
            return
        }
        validatingKeys.insert(key)
        lock.unlock()
        Task { @MainActor [weak self] in
            await self?.validateStaleRecord(key)
        }
    }

    /// Coalesces refresh requests for one threadId on the MainActor.
    private func scheduleSessionRefresh(threadId: String) {
        guard !threadId.isEmpty else { return }
        lock.lock()
        if refreshingThreadIds.contains(threadId) {
            pendingRefreshThreadIds.insert(threadId)
            lock.unlock()
            return
        }
        refreshingThreadIds.insert(threadId)
        lock.unlock()
        Task { @MainActor [weak self] in
            await self?.refreshSessionFromChatStore(threadId: threadId)
        }
    }

    @MainActor
    private func refreshSessionFromChatStore(threadId: String) async {
        while true {
            await refreshOnceFromChatStore(threadId: threadId)
            lock.lock()
            refreshingThreadIds.remove(threadId)
            if pendingRefreshThreadIds.remove(threadId) != nil {
                refreshingThreadIds.insert(threadId)
                lock.unlock()
                continue
            }
            lock.unlock()
            return
        }
    }

    @MainActor
    private func refreshOnceFromChatStore(threadId: String) async {
        let session = await ChatStore.shared.getSession(threadId)
        guard let session else {
            forgetThread(threadId: threadId)
            return
        }
        await applySessionSnapshot(session)
    }

    @MainActor
    private func applySessionSnapshot(_ session: ChatSession) async {
        guard let botId = session.botId, !botId.isEmpty, session.source == "bot", !session.isArchivedBotSegment else {
            forgetThread(threadId: session.id)
            return
        }
        let key = ThreadKey(botId: botId, threadId: session.id)
        let record = store.record(botId: botId, threadId: session.id)
        if record?.state.isActive == true {
            scheduleValidationIfNeeded(for: key)
            return
        }
        let anchor = lock.withLock { recovery[key] }
        guard anchor?.deliveryId == nil else { return }
        let reply = await ChatStore.shared.latestBotReply(sessionId: session.id, after: anchor?.updatedAt)
        let running = isSessionRunningOnMain(botId: botId, threadId: session.id)
        let fetchedAt = now()

        lock.lock()
        defer { lock.unlock() }
        // If the dispatcher wrote a newer state while this ChatStore read was
        // in flight, the snapshot may predate the final assistant message.
        // Keep the authoritative dispatcher state instead of regressing it.
        guard inFlight[key] == nil, recovery[key] == anchor,
              store.record(botId: botId, threadId: session.id) == record else { return }
        if anchor != nil, reply != nil, !running { saveRecoveryLocked(nil, for: key) }
        sessionCache[key] = SessionCacheEntry(
            botId: botId,
            threadId: session.id,
            reply: reply,
            updatedAt: session.updatedAt,
            isRunning: running,
            fetchedAt: fetchedAt
        )
        if !running, let reply, let record,
           case .completed(let existingReply) = record.state, existingReply != reply {
            // Keep completed threads in sync with successful UI follow-ups.
            _ = store.setState(botId: botId, threadId: session.id, state: .completed(reply: reply))
        }
    }

    /// Called when ChatStore no longer has the session (or the row is not a
    /// Bot session): drop cached fallbacks and any non-live persisted record so
    /// `threadStatus` returns nil (router 404).
    private func forgetThread(threadId: String) {
        lock.lock()
        let cacheKeys = sessionCache.keys.filter { $0.threadId == threadId }
        for key in cacheKeys {
            sessionCache.removeValue(forKey: key)
        }
        lock.unlock()

        let records = store.allRecords().filter { $0.threadId == threadId }
        for record in records {
            let key = ThreadKey(botId: record.botId, threadId: record.threadId)
            lock.lock()
            let live = inFlight[key] != nil || SessionActivityTracker.isActiveThreadSafe(threadId)
            if !live {
                pendingValidation.remove(key)
            }
            lock.unlock()
            if !live {
                _ = store.remove(botId: record.botId, threadId: record.threadId)
            }
        }
    }

    @MainActor
    private func isSessionRunningOnMain(botId: String, threadId: String) -> Bool {
        if SessionActivityTracker.shared.activeSessions.contains(threadId) {
            return true
        }
        return LocalSwiftBotRuntime.shared.isRunning(sessionId: threadId)
    }

    // MARK: - Thread records

    /// Caller holds lock. Match the thread store's timestamp encoding exactly
    /// so a leftover anchor can never validate a different working record.
    private func saveRecoveryLocked(_ anchor: RecoveryAnchor?, for key: ThreadKey) {
        recovery[key] = anchor
        let cutoff = now().addingTimeInterval(-Self.completedTTL)
        recovery = recovery.filter { inFlight[$0.key] != nil || $0.value.updatedAt >= cutoff }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        do {
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            try encoder.encode(recovery).write(to: store.fileURL.appendingPathExtension("recovery"), options: .atomic)
        } catch {
            AppLogger(category: "BotAPI").warning("Could not save Bot turn recovery metadata: \(error)")
        }
    }

    private func setActiveLocked(_ state: BotAPIThreadStoreState, key: ThreadKey, deliveryId: String?) {
        let timestamp = now()
        _ = store.setState(botId: key.botId, threadId: key.threadId, state: state, at: timestamp)
        saveRecoveryLocked(RecoveryAnchor(deliveryId: deliveryId, updatedAt: timestamp), for: key)
    }

    /// Reserves `key` as `.working`. Returns a non-nil outcome when the thread
    /// already has an active turn (or pending approval), in which case no new
    /// turn may start.
    private func reserveTurn(key: ThreadKey, deliveryId: String) -> BotTriggerOutcome? {
        lock.lock()
        defer { lock.unlock() }
        // The bounded disk store may expire or evict a still-running turn.
        if inFlight[key] != nil {
            return store.state(botId: key.botId, threadId: key.threadId) == .needsApproval
                ? .needsApproval(threadId: key.threadId) : .working(threadId: key.threadId)
        }
        if let record = store.record(botId: key.botId, threadId: key.threadId) {
            let tracking = SessionActivityTracker.isActiveThreadSafe(key.threadId)
            let isPendingValidation = pendingValidation.contains(key)
            // A record that survived a relaunch blocks only after the live
            // runtime/tracker confirms it is still running; otherwise a new
            // turn replaces it.
            let verifiedRunning = tracking || !isPendingValidation
            if record.state.isActive && verifiedRunning {
                switch record.state {
                case .working:
                    return .working(threadId: key.threadId)
                case .needsApproval:
                    if isPendingValidation {
                        return .working(threadId: key.threadId)
                    }
                    return .needsApproval(threadId: key.threadId)
                case .completed:
                    break
                }
            }
        }
        inFlight[key] = deliveryId
        pendingValidation.remove(key)
        sessionCache.removeValue(forKey: key)
        setActiveLocked(.working, key: key, deliveryId: deliveryId)
        return nil
    }

    private func markNeedsApproval(key: ThreadKey, deliveryId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight[key] == deliveryId else { return }
        setActiveLocked(.needsApproval, key: key, deliveryId: deliveryId)
    }

    private func resumeWorking(key: ThreadKey, deliveryId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight[key] == deliveryId else { return }
        setActiveLocked(.working, key: key, deliveryId: deliveryId)
    }

    private func ownsDeliveryLocked(_ key: ThreadKey, deliveryId: String?) -> Bool {
        if let live = inFlight[key] { return live == deliveryId }
        return pendingValidation.contains(key) && recovery[key]?.deliveryId == deliveryId
    }

    private func completeTurn(key: ThreadKey, deliveryId: String, reply: String) -> BotTriggerOutcome {
        lock.withLock { completeTurnLocked(key: key, deliveryId: deliveryId, reply: reply) }
    }

    @discardableResult
    private func completeTurnLocked(key: ThreadKey, deliveryId: String, reply: String) -> BotTriggerOutcome {
        guard ownsDeliveryLocked(key, deliveryId: deliveryId) else { return .failed(reason: "Bot turn superseded") }
        let timestamp = now()
        inFlight.removeValue(forKey: key)
        pendingValidation.remove(key)
        _ = store.setState(
            botId: key.botId,
            threadId: key.threadId,
            state: .completed(reply: reply)
        )
        saveRecoveryLocked(nil, for: key)
        sessionCache[key] = SessionCacheEntry(
            botId: key.botId,
            threadId: key.threadId,
            reply: reply,
            updatedAt: timestamp,
            isRunning: false,
            fetchedAt: timestamp
        )
        return .completed(reply: reply, threadId: key.threadId)
    }

    /// Polling has no failure case. Remove the active record (404) and
    /// suppress unanchored cache fallback for this interrupted request.
    @discardableResult
    private func interruptTurnLocked(key: ThreadKey, deliveryId: String?, reason: String) -> BotTriggerOutcome {
        guard ownsDeliveryLocked(key, deliveryId: deliveryId) else { return .failed(reason: "Bot turn superseded") }
        inFlight.removeValue(forKey: key)
        pendingValidation.remove(key)
        sessionCache.removeValue(forKey: key)
        saveRecoveryLocked(RecoveryAnchor(deliveryId: nil, updatedAt: now()), for: key)
        _ = store.remove(botId: key.botId, threadId: key.threadId)
        AppLogger(category: "BotAPI").warning("Bot API turn failed for bot \(key.botId): \(reason)")
        return .failed(reason: reason)
    }
}

// MARK: - TurnWaiter

/// Coordinates the synchronous `dispatch` caller with the MainActor task.
/// Signals a "ready" result (prepared / immediate outcome) and optionally a
/// final "done" result for a turn that actually started.
private final class TurnWaiter: @unchecked Sendable {
    struct ReadyResult {
        let outcome: BotTriggerOutcome
        let willComplete: Bool
    }

    private let lock = NSLock()
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let doneSemaphore = DispatchSemaphore(value: 0)

    private var readyOutcome: BotTriggerOutcome?
    private var readyWillComplete = false
    private var doneOutcome: BotTriggerOutcome?
    private var abandoned = false

    var isAbandoned: Bool {
        lock.lock()
        defer { lock.unlock() }
        return abandoned
    }

    /// Returns false when the caller already timed out / the result was set.
    @discardableResult
    func resolveReady(_ outcome: BotTriggerOutcome, willComplete: Bool) -> Bool {
        lock.lock()
        guard !abandoned, readyOutcome == nil else {
            lock.unlock()
            return false
        }
        readyOutcome = outcome
        readyWillComplete = willComplete
        lock.unlock()
        readySemaphore.signal()
        return true
    }

    func resolveDone(_ outcome: BotTriggerOutcome) {
        lock.lock()
        guard !abandoned, doneOutcome == nil else {
            lock.unlock()
            return
        }
        doneOutcome = outcome
        lock.unlock()
        doneSemaphore.signal()
    }

    func waitReady(timeout: TimeInterval) -> ReadyResult? {
        if readySemaphore.wait(timeout: .now() + max(0, timeout)) != .success {
            abandon()
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        guard let readyOutcome else { return nil }
        return ReadyResult(outcome: readyOutcome, willComplete: readyWillComplete)
    }

    func waitDone(timeout: TimeInterval) -> BotTriggerOutcome? {
        if doneSemaphore.wait(timeout: .now() + max(0, timeout)) != .success {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        return doneOutcome
    }

    private func abandon() {
        lock.lock()
        abandoned = true
        lock.unlock()
    }
}
