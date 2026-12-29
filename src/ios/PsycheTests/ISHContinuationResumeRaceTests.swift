import XCTest
@testable import Psyche

/// [T-ish-continuation-double-resume] Regression coverage for the
/// EXC_BREAKPOINT (SIGTRAP) crash reported 2026-08-14 21:26 on iOS 27
/// ("github triggered action"): `ISHExecutionCoordinator.execute` guarded its
/// `CheckedContinuation` with a bare `var resumed`, read and written from up to
/// four threads. The check and the set were separate operations, so two racers
/// could both pass the check and resume the same continuation — which is a
/// fatalError in the Swift runtime.
///
/// The racing paths, all able to reach the same continuation:
///   • completion  — main queue (processDidExit's dispatch_after)
///   • completion  — global utility queue (sweepStaleContexts → finalizeContext)
///   • pid < 0     — the calling thread, synchronously
///   • timeout or deferred Stop on a global worker
///
/// Exercise the production registration and completion lock, including the
/// case where the process exits before executeExecutable returns its pid.
final class ISHContinuationResumeRaceTests: XCTestCase {
    private let registry = ISHShellRegistry()

    private func newCommand() -> ISHShellRegistry.Command {
        registry.command(sessionId: "P", ownerId: nil)
    }

    func testExitBeforePidNeverRegistersOrArmsTimeout() {
        let command = newCommand()
        XCTAssertTrue(command.claim())
        XCTAssertFalse(command.arm(pid: 42, timeout: 0, abandon: { XCTFail() }, onTimeout: { XCTFail() }))
        XCTAssertFalse(registry.hasRunning(sessionId: "P", ownerId: nil))
        XCTAssertTrue(registry.targets(sessionId: nil, ownerId: nil).isEmpty)
    }

    func testArmRacingExitLeavesNoStopHandle() {
        for _ in 0..<500 {
            let command = newCommand()
            DispatchQueue.concurrentPerform(iterations: 2) { i in
                if i == 0 {
                    _ = command.arm(pid: 1, timeout: 600, abandon: { XCTFail() }, onTimeout: { XCTFail() })
                } else {
                    XCTAssertTrue(command.claim())
                }
            }
            XCTAssertFalse(command.isRunning)
            XCTAssertTrue(registry.targets(sessionId: nil, ownerId: nil).isEmpty)
        }
    }

    func testStopTargetsShareOneOwnerFilterAndCannotReviveAfterPidReuse() {
        let commands: [(String, String?, Int32)] = [
            ("P", "P", 40), ("P", "B1", 49), ("P", "B2", 52), ("P", nil, 60), ("Q", nil, 70)
        ]
        let abandoned = ManagedAtomicCounter()
        let running = commands.map { sid, owner, pid in
            let command = registry.command(sessionId: sid, ownerId: owner)
            XCTAssertTrue(command.arm(pid: pid, timeout: 600, abandon: {
                if command.claim() { abandoned.increment() }
            }, onTimeout: { XCTFail() }))
            return command
        }
        defer { running.forEach { _ = $0.claim() } }
        XCTAssertEqual(registry.targets(sessionId: "P", ownerId: nil).map(\.pid).sorted(), [40, 49, 52, 60])
        XCTAssertEqual(registry.targets(sessionId: "P", ownerId: "P").map(\.pid).sorted(), [40, 60])
        XCTAssertTrue(registry.hasRunning(sessionId: "P", ownerId: "B1"))
        let pending = registry.targets(sessionId: "P", ownerId: "B1")
        XCTAssertEqual(pending.map(\.pid), [49])
        pending.forEach { $0.abandon() }
        XCTAssertEqual(abandoned.value, 1)
        XCTAssertFalse(registry.hasRunning(sessionId: "P", ownerId: "B1"))
        XCTAssertTrue(registry.hasRunning(sessionId: "P", ownerId: "B2"))
        let replacement = registry.command(sessionId: "P", ownerId: "B1")
        XCTAssertTrue(replacement.arm(pid: 49, timeout: 600, abandon: { XCTFail() }, onTimeout: { XCTFail() }))
        pending.forEach { $0.abandon() }
        XCTAssertFalse(pending.first?.command.isRunning ?? true)
        XCTAssertTrue(replacement.isRunning)
        XCTAssertTrue(replacement.claim())
        registry.forget(sessionId: "P")
        XCTAssertEqual(registry.targets(sessionId: nil, ownerId: nil).map(\.pid), [70])
        XCTAssertTrue(running[0].claim(), "a forgotten command can still finish")
    }

    func testTimerCanWinOnceAndUnregisterItself() {
        let command = newCommand()
        let done = expectation(description: "timed out")
        XCTAssertTrue(command.arm(pid: 1, timeout: 0.001, abandon: { XCTFail() }) {
            XCTAssertTrue(command.claim())
            done.fulfill()
        })
        wait(for: [done], timeout: 3)
        XCTAssertFalse(command.claim())
        XCTAssertFalse(registry.hasRunning(sessionId: "P", ownerId: nil))
    }

    func testCompletedCommandReleasesTimeoutCapturesWithoutWaitingForDeadline() {
        final class Probe {
            let released: XCTestExpectation
            init(_ released: XCTestExpectation) { self.released = released }
            deinit { released.fulfill() }
        }
        let released = expectation(description: "timeout released")
        let command = newCommand()
        do {
            let probe = Probe(released)
            XCTAssertTrue(command.arm(pid: 1, timeout: 900, abandon: { _ = probe }) { _ = probe })
            XCTAssertFalse(command.arm(pid: 2, timeout: 1, abandon: { XCTFail() }) { XCTFail() })
        }
        XCTAssertTrue(command.claim())
        wait(for: [released], timeout: 3)
    }

    func testActivityKeepsSiblingsAndIgnoresLatePidCallbacks() {
        var activity = ISHShellActivity()
        let a = activity.begin()
        let b = activity.begin()
        let now = Date()
        activity.start(b, pid: 7, at: now.addingTimeInterval(1))
        activity.start(a, pid: 4, at: now)
        XCTAssertEqual(activity.pids, [4, 7])
        XCTAssertEqual(activity.startTime, now)
        activity.finish(a)
        activity.start(a, pid: 8, at: now)
        XCTAssertEqual(activity.pids, [7])
        XCTAssertEqual(activity.startTime, now.addingTimeInterval(1))
        let c = activity.begin()
        activity.removeAll()
        activity.start(c, pid: 4, at: now)
        activity.finish(b)
        XCTAssertTrue(activity.pids.isEmpty)
        XCTAssertNil(activity.startTime)
    }

    /// The core invariant: under heavy multi-threaded contention exactly ONE
    /// caller is allowed to resume. Anything >1 is the crash; 0 would be a hang.
    func testExactlyOneClaimWinsUnderHeavyContention() {
        for round in 0..<500 {
            let claim = newCommand()
            let winners = ManagedAtomicCounter()
            // 8 concurrent racers per round, dispatched together so they land
            // inside each other's check-then-set window as often as possible.
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                if claim.claim() { winners.increment() }
            }
            XCTAssertEqual(winners.value, 1, "round \(round): expected exactly one winner")
        }
    }

    /// The four production call sites do not arrive simultaneously — completion
    /// and timeout typically land microseconds apart on DIFFERENT queues. Model
    /// that shape explicitly (main + global utility + a calling thread) rather
    /// than relying only on concurrentPerform's thread pool.
    func testClaimIsExclusiveAcrossDistinctQueues() {
        for _ in 0..<200 {
            let claim = newCommand()
            let winners = ManagedAtomicCounter()
            let group = DispatchGroup()

            // completion via main-queue dispatch_after (processDidExit)
            group.enter()
            DispatchQueue.main.async { if claim.claim() { winners.increment() }; group.leave() }
            // completion via the stale-context sweeper (global utility queue)
            group.enter()
            DispatchQueue.global(qos: .utility).async { if claim.claim() { winners.increment() }; group.leave() }
            // timeout on its own queue
            group.enter()
            DispatchQueue.global(qos: .utility).async { if claim.claim() { winners.increment() }; group.leave() }
            // pid < 0, synchronous on the calling thread
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { if claim.claim() { winners.increment() }; group.leave() }

            // The main-queue blocks need the runloop to turn; wait without
            // blocking main so this cannot deadlock against them.
            let done = expectation(description: "all racers finished")
            group.notify(queue: .global()) { done.fulfill() }
            wait(for: [done], timeout: 5)

            XCTAssertEqual(winners.value, 1, "exactly one queue may win the resume")
        }
    }

    /// A losing claimant must return false rather than throwing or blocking, so
    /// the production `guard claimResume() else { return }` simply falls through.
    /// Also pins that a claim is permanent — a second attempt by the winner
    /// itself never re-wins (the completion path can be re-entered by the
    /// sweeper for the same context).
    func testClaimIsIdempotentAndPermanent() {
        let claim = newCommand()
        XCTAssertTrue(claim.claim(), "first caller wins")
        XCTAssertFalse(claim.claim(), "same caller must not win twice")
        XCTAssertFalse(claim.claim(), "still refused on further attempts")
    }

    /// Minimal thread-safe counter — XCTest has no built-in, and using a bare
    /// `var` here would make the test itself racy and its failures meaningless.
    private final class ManagedAtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }
}
