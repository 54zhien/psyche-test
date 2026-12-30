import Foundation

/// One registration covers both the process to signal and the result to
/// return if the process cannot exit. Stop must work even when the coordinator
/// actor is blocked inside iSH. No kernel call or callback runs under this lock.
final class ISHShellRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [ObjectIdentifier: Target] = [:]

    struct Target: Sendable {
        let command: Command
        let pid: Int32

        func stop() { command.requestStop() }
        func abandon() { command.abandonIfRunning() }
    }

    final class Command: @unchecked Sendable {
        let sessionId: String
        let ownerId: String?
        private let registry: ISHShellRegistry
        // All mutable fields are protected by registry.lock.
        private var finished = false
        private var stopRequested = false
        private var publishedPid: Int32 = 0
        private var onStop: (() -> Void)?
        private var timer: DispatchSourceTimer?
        private var onAbandon: (() -> Void)?

        fileprivate init(registry: ISHShellRegistry, sessionId: String, ownerId: String?) {
            self.registry = registry
            self.sessionId = sessionId
            self.ownerId = ownerId
        }

        fileprivate func matches(sessionId: String?, ownerId: String?) -> Bool {
            (sessionId == nil || self.sessionId == sessionId)
                && (ownerId == nil || (self.ownerId ?? self.sessionId) == ownerId)
        }

        /// A queued Stop can outlive the command and even its pid.
        var isRunning: Bool {
            registry.lock.lock()
            defer { registry.lock.unlock() }
            return timer != nil
        }

        var pid: Int32 {
            registry.lock.lock()
            defer { registry.lock.unlock() }
            return publishedPid
        }

        /// PID zero is a real Stop target while mounting or inside fork/exec.
        /// A UI reservation can already have been stopped before arm runs.
        @discardableResult
        func arm(pid: Int32 = 0, timeout: TimeInterval, abandon: @escaping () -> Void,
                 stop: @escaping () -> Void = {}, onTimeout: @escaping () -> Void) -> Bool {
            registry.lock.lock()
            guard !finished, timer == nil, pid >= 0 else {
                registry.lock.unlock()
                return false
            }
            let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            source.setEventHandler(handler: onTimeout)
            source.schedule(deadline: .now() + timeout)
            timer = source
            publishedPid = pid
            onStop = stop
            onAbandon = abandon
            registry.active[ObjectIdentifier(self)] = Target(command: self, pid: pid)
            let cancelled = stopRequested
            source.activate()
            registry.lock.unlock()
            if cancelled { abandon() }
            return !cancelled
        }

        enum Publication { case running, cancelled, finished }

        /// A timed-out launch still owns its eventual guest. A normal early
        /// exit, in contrast, needs no signal and must never revive UI state.
        func publish(pid: Int32) -> Publication {
            registry.lock.lock()
            defer { registry.lock.unlock() }
            if stopRequested { return .cancelled }
            guard !finished, timer != nil, pid > 0, publishedPid == 0 else { return .finished }
            publishedPid = pid
            if registry.active[ObjectIdentifier(self)] != nil {
                registry.active[ObjectIdentifier(self)] = Target(command: self, pid: pid)
            }
            return .running
        }

        fileprivate func requestStop() {
            registry.lock.lock()
            guard !finished else { registry.lock.unlock(); return }
            stopRequested = true
            let handler = publishedPid > 0 ? onStop : onAbandon
            registry.lock.unlock()
            handler?()
        }

        /// Exactly one of normal exit, launch failure, timeout and Stop may
        /// resume the continuation. Release captures outside the critical
        /// section, without retaining the transcript until the old deadline.
        func claim(cancelled: Bool = false) -> Bool {
            registry.lock.lock()
            guard !finished else {
                registry.lock.unlock()
                return false
            }
            finished = true
            stopRequested = stopRequested || cancelled
            let stop = onStop
            onStop = nil
            let source = timer
            let handler = onAbandon
            timer = nil
            onAbandon = nil
            registry.active.removeValue(forKey: ObjectIdentifier(self))
            registry.lock.unlock()
            source?.cancel()
            withExtendedLifetime((handler, stop)) {}
            return true
        }

        fileprivate func abandonIfRunning() {
            registry.lock.lock()
            let handler = onAbandon
            registry.lock.unlock()
            handler?()
        }
    }

    func command(sessionId: String, ownerId: String?) -> Command {
        Command(registry: self, sessionId: sessionId, ownerId: ownerId)
    }

    /// Register on the caller before it suspends to enter the coordinator.
    func reserve(sessionId: String, ownerId: String?) -> Command {
        let command = command(sessionId: sessionId, ownerId: ownerId)
        lock.lock()
        active[ObjectIdentifier(command)] = Target(command: command, pid: 0)
        lock.unlock()
        return command
    }

    func targets(sessionId: String?, ownerId: String?) -> [Target] {
        lock.lock()
        defer { lock.unlock() }
        return active.values.filter { $0.command.matches(sessionId: sessionId, ownerId: ownerId) }
    }

    func hasRunning(sessionId: String, ownerId: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active.values.contains { $0.command.matches(sessionId: sessionId, ownerId: ownerId) }
    }

    /// Forget the session without killing processes. They can still complete
    /// or time out, and a delayed Stop already in progress keeps its targets.
    func forget(sessionId: String) {
        lock.lock()
        active = active.filter { $0.value.command.sessionId != sessionId }
        lock.unlock()
    }
}

/// UI state, updated on the owning view model's main actor. A launch has an
/// identity before the pid is known, so a late callback cannot resurrect a
/// stopped or finished command or clear a newer one that reused the same pid.
struct ISHShellActivity {
    private struct Entry {
        var pid: Int32?
        var started: Date?
    }
    private var entries: [UUID: Entry] = [:]

    var hasPendingLaunch: Bool { entries.values.contains { $0.pid == nil } }
    var pids: Set<Int32> { Set(entries.values.compactMap(\.pid)) }
    var startTime: Date? { entries.values.compactMap(\.started).min() }

    mutating func begin() -> UUID {
        let id = UUID()
        entries[id] = Entry()
        return id
    }

    mutating func start(_ id: UUID, pid: Int32, at date: Date) {
        guard pid > 0, entries[id] != nil else { return }
        entries[id] = Entry(pid: pid, started: date)
    }

    mutating func finish(_ id: UUID) { entries.removeValue(forKey: id) }
    mutating func removeAll() { entries.removeAll() }
}
