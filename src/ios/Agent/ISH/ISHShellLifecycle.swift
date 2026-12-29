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

        func abandon() { command.abandonIfRunning() }
    }

    final class Command: @unchecked Sendable {
        let sessionId: String
        let ownerId: String?
        private let registry: ISHShellRegistry
        // All mutable fields are protected by registry.lock.
        private var finished = false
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

        /// Immediate exit can win before executeExecutable returns the pid.
        /// Publish either all of the stop/timeout state or none of it.
        func arm(pid: Int32, timeout: TimeInterval, abandon: @escaping () -> Void,
                 onTimeout: @escaping () -> Void) -> Bool {
            registry.lock.lock()
            defer { registry.lock.unlock() }
            guard !finished, timer == nil, pid > 0 else { return false }
            let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            source.setEventHandler(handler: onTimeout)
            source.schedule(deadline: .now() + timeout)
            timer = source
            onAbandon = abandon
            registry.active[ObjectIdentifier(self)] = Target(command: self, pid: pid)
            source.activate()
            return true
        }

        /// Exactly one of normal exit, launch failure, timeout and Stop may
        /// resume the continuation. Release captures outside the critical
        /// section, without retaining the transcript until the old deadline.
        func claim() -> Bool {
            registry.lock.lock()
            guard !finished else {
                registry.lock.unlock()
                return false
            }
            finished = true
            let source = timer
            let handler = onAbandon
            timer = nil
            onAbandon = nil
            registry.active.removeValue(forKey: ObjectIdentifier(self))
            registry.lock.unlock()
            source?.cancel()
            withExtendedLifetime(handler) {}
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
