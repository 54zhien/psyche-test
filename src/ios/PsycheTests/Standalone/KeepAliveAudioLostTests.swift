#!/usr/bin/env swift
// [T-bka-audio-dead-watchdog] Field kill, 2026-10-09 18:01, build 1.15 (15):
// a sub-agent task running in the background was killed with no dialog.
// A call took the audio (interruption began 18:00:18, route -> Receiver);
// the route-change restart ran during the call; the call ended 18:00:27
// (route -> Speaker) with the engine still reporting "running", then the
// engine stopped and no `.ended` interruption ever came. For 30 s the 5 s
// timer logged silentAudio=false / bgRemaining 27..2 s and did nothing; the
// background-task expiry handler then re-armed on the SETTING ("keep-alive is
// active") with 4 s left, and the app was killed. The same sequence at
// 17:57:56 survived only because the user reopened the app with 18 s left.
//
//   [1] SilentAudioWatchdog / BGTaskExpiryPolicy (BackgroundKeepAliveManager)
//   [2] BackgroundKillClassifier (CrashReporter): the heartbeat names this kill
//   [3] the 10-09 sequence replayed over the shipping decisions
//   [4] source guards: the three watchdog callers, the expiry handler, the
//       continued-task retry on foreground, the heartbeat field
//
// Run: swift KeepAliveAudioLostTests.swift   (needs swiftc)
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}
let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    ((try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        .replacingOccurrences(of: "\r\n", with: "\n")
}
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r0 = s.range(of: a), let r1 = s.range(of: b, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}
func run(_ exe: String, _ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

let managerSplit = ["BackgroundKeepAliveManager.swift", "BackgroundKeepAliveManager+Setup.swift", "BackgroundKeepAliveManager+LocationAndEvaluate.swift", "BackgroundKeepAliveManager+Notifications.swift", "BackgroundKeepAliveManager+LocationSession.swift", "BackgroundKeepAliveManager+SilentAudio.swift", "BackgroundKeepAliveManager+LiveActivity.swift", "BackgroundInterruptionTracker.swift", "BackgroundInterruptionBanner.swift", "BackgroundTaskNotificationID.swift", "BackgroundKeepAliveManager+ContinuedProcessing.swift", "UserAttention.swift", "BackgroundKeepAliveManager+DebugProfile.swift", "Watchdogs.swift", "ContinuedCardStatus.swift"]
let manager = managerSplit.map { source("Agent/Background/" + $0) }.joined(separator: "\n")
let reporter = source("Diagnostics/CrashReporter.swift")
let bgTask = source("Agent/Chat/AIChatViewModel+BackgroundTask.swift")
guard let begin = between(bgTask, "func beginBackgroundProcessing() {", "    /// [T-bgnotif-outcome] This turn"),
      let cycle = between(manager, "    private(set) var foregroundGeneration", "    // MARK: - Continued processing"),
      let master = between(manager, "    private static func enabledByDefault", "    @Published var locationTrackingEnabled"),
      let speech = between(manager, "    @Published var backgroundSpeakEnabled", "    /// When enabled, posts local notifications"),
      let policy = between(manager, "// BEGIN SilentAudioWatchdog", "// END SilentAudioWatchdog"),
      let classifier = between(reporter, "// BEGIN BackgroundKillClassifier", "// END BackgroundKillClassifier") else {
    print("❌ SilentAudioWatchdog / BackgroundKillClassifier block not found"); exit(1)
}

// Use a deterministic monotonic clock and an isolated preferences domain.
let grantCode = begin.replacingOccurrences(of: "ProcessInfo.processInfo.systemUptime", with: "UIApplication.shared.uptime")
let preferences = ("private(set) var foregroundGeneration" + cycle + "private static func enabledByDefault" + master
                   + "var backgroundSpeakEnabled" + speech)
    .replacingOccurrences(of: "@Published ", with: "")
    .replacingOccurrences(of: "UserDefaults.standard", with: "testDefaults")
let harness = #"""
import Foundation
"""# + policy + classifier + #"""

var fails = 0
func CHECK(_ label: String, _ ok: Bool) { print("  \(ok ? "PASS" : "FAIL") \(label)"); if !ok { fails += 1 } }
typealias W = SilentAudioWatchdog
typealias E = BGTaskExpiryPolicy
typealias C = BackgroundKillClassifier

print("[1] watchdog")
CHECK("playing: nothing to do", W.decide(wantsKeepAlive: true, markedActive: true, engineRunning: true) == .none)
CHECK("marked active but the engine is dead: restart", W.decide(wantsKeepAlive: true, markedActive: true, engineRunning: false) == .restart)
CHECK("wanted but never started: evaluate", W.decide(wantsKeepAlive: true, markedActive: false, engineRunning: false) == .evaluate)
CHECK("not wanted (foreground, idle, reply speech owns the audio): never touched",
      W.decide(wantsKeepAlive: false, markedActive: true, engineRunning: false) == .none
      && W.decide(wantsKeepAlive: false, markedActive: false, engineRunning: false) == .none)

print("[2] background-task expiry")
CHECK("continued task holds the app: end only", E.decide(continuedTaskRunning: true, keepAliveConfigured: true, silentAudioPlaying: false) == .endOnly)
CHECK("audio really playing: re-arm", E.decide(continuedTaskRunning: false, keepAliveConfigured: true, silentAudioPlaying: true) == .rearm)
CHECK("keep-alive ON in Settings but audio dead: suspend, never re-arm",
      E.decide(continuedTaskRunning: false, keepAliveConfigured: true, silentAudioPlaying: false) == .suspend)
CHECK("keep-alive off: suspend (as before)", E.decide(continuedTaskRunning: false, keepAliveConfigured: false, silentAudioPlaying: false) == .suspend)
CHECK("audio playing for reply speech with keep-alive off does not re-arm",
      E.decide(continuedTaskRunning: false, keepAliveConfigured: false, silentAudioPlaying: true) == .suspend)

print("[3] crash classification from the heartbeat")
let last: [String: Any] = ["configured": true, "audioPlaying": false, "continued": false, "bgRemaining": 2,
                           "audioInterruption": "began", "audioInterruptionAgoS": 42]
CHECK("the 10-09 heartbeat is named",
      C.keepAliveLost(last) == "Background time ran out (likely) — keep-alive audio was not playing (interrupted 42 s earlier, e.g. by a call, and not restored); 2 s of background time left at the last heartbeat")
CHECK("no keep-alive configured", C.keepAliveLost(["configured": false, "audioPlaying": false, "continued": false, "bgRemaining": 7])
      == "Background time ran out (likely) — no keep-alive was active; 7 s of background time left at the last heartbeat")
CHECK("unlimited background time is not this kill", C.keepAliveLost(["configured": true, "audioPlaying": false, "continued": false, "bgRemaining": -1]) == nil)
CHECK("audio playing, or a continued task, is not this kill",
      C.keepAliveLost(["configured": true, "audioPlaying": true, "continued": false, "bgRemaining": 3]) == nil
      && C.keepAliveLost(["configured": true, "audioPlaying": false, "continued": true, "bgRemaining": 3]) == nil)
CHECK("plenty of time left is not this kill; an old heartbeat without the field neither",
      C.keepAliveLost(["configured": true, "audioPlaying": false, "continued": false, "bgRemaining": 28]) == nil && C.keepAliveLost(nil) == nil)
CHECK("an interruption that ended is not blamed",
      C.keepAliveLost(["configured": true, "audioPlaying": false, "continued": false, "bgRemaining": 3, "audioInterruption": "ended", "audioInterruptionAgoS": 9])
      == "Background time ran out (likely) — keep-alive audio was not playing; 3 s of background time left at the last heartbeat")
CHECK("heartbeat line", C.heartbeatLine(last) == "audio=not playing, continued task=no, background time=2 s, last audio interruption began 42 s ago")
CHECK("heartbeat line, healthy", C.heartbeatLine(["configured": true, "audioPlaying": true, "continued": false, "bgRemaining": -1]) == "audio=playing, continued task=no, background time=unlimited")

print("[4] 2026-10-09 18:00, replayed")
// (second, markedActive, engineRunning) as the log shows them; the 5 s timer
// ticks at :25 :30 :35 … The old build acted on none of them.
var restartedAt: Int?
var engineRunning = true
for second in stride(from: 25, through: 60, by: 5) {
    if second >= 30 && restartedAt == nil { engineRunning = false }   // call ended :27, engine stopped
    if W.decide(wantsKeepAlive: true, markedActive: true, engineRunning: engineRunning) == .restart, restartedAt == nil {
        restartedAt = second; engineRunning = true
    }
}
CHECK("the first tick after the engine died restarts it (18:00:30, 28 s before the expiry)", restartedAt == 30)
CHECK("with the audio back, the 18:00:58 expiry re-arms", E.decide(continuedTaskRunning: false, keepAliveConfigured: true, silentAudioPlaying: engineRunning) == .rearm)
CHECK("had the restart failed, the expiry suspends instead of dying on a 4 s grant",
      E.decide(continuedTaskRunning: false, keepAliveConfigured: true, silentAudioPlaying: false) == .suspend)
print("[5] shipping grant handler with a controllable UIKit clock")
struct Grant: Equatable {
    let rawValue: Int
    static let invalid = Grant(rawValue: -1)
}
class UIApplication {
    static let shared = UIApplication()
    let backgroundTimeRemaining = 5.0
    var callbacks: [() -> Void] = []
    var events: [String] = []
    var refuse = false
    var uptime = 0.0
    func expireLatest(after seconds: Double = 1) {
        uptime += seconds
        callbacks.last?()
    }
    func beginBackgroundTask(withName: String, expiration: @escaping () -> Void) -> Grant {
        if refuse { events.append("refused"); return .invalid }
        callbacks.append(expiration)
        events.append("begin\(callbacks.count)")
        return Grant(rawValue: callbacks.count)
    }
    func endBackgroundTask(_ id: Grant) { events.append("end\(id.rawValue)") }
}
struct SessionActivityTracker { static let shared = Self(); let activeSessions = ["busy"] }
struct Log { func info(_ s: String) {}; func warning(_ s: String) {} }
let logger = Log()
let suite = "KeepAliveAudioLostTests." + UUID().uuidString
let testDefaults = UserDefaults(suiteName: suite)!
class BackgroundKeepAliveManager {
    static let shared = BackgroundKeepAliveManager()
    var continuedTaskRunning = false, silentAudioIsPlaying = true
    func stopSilentAudio(reason: String) {}
    func evaluateContinuedProcessing(caller: String) {}
    \#(preferences)
}
class BackgroundInterruptionTracker {
    static let shared = BackgroundInterruptionTracker()
    var count = 0
    func recordInterruption() { count += 1 }
}
class Block {
    enum Status { case running, streaming, done }
    let toolStatus: Status, id: Int
    var wasBackgroundSuspended = false
    init(_ status: Status, _ id: Int) { toolStatus = status; self.id = id }
}
struct Message {
    enum Role { case assistant }
    let role = Role.assistant
    let blocks = [Block(.running, 1), Block(.streaming, 2), Block(.done, 3)]
}
enum ContinuedRunHintStore { static var blockIds: Set = [1, 2, 3] }
class AIChatViewModel {
    var backgroundTaskID = Grant.invalid, backgroundTaskGeneration: UUID?
    var backgroundSuspended = false, stops = 0
    let messages = [Message()]
    static var liveBackgroundTaskCount = 0
    static func noteBackgroundTaskBegan() { liveBackgroundTaskCount += 1 }
    static func noteBackgroundTaskEnded() { liveBackgroundTaskCount -= 1 }
    func startBackgroundStatusTimer() {}
    func stopForBackgroundExpiration() {
        stops += 1
        // Model the synchronous release in endBackgroundProcessing(expired).
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        Self.noteBackgroundTaskEnded()
        backgroundTaskID = .invalid
        backgroundTaskGeneration = nil
    }
    func beginBackgroundProcessing() {
    \#(grantCode)
}
let app = UIApplication.shared, vm = AIChatViewModel(), ka = BackgroundKeepAliveManager.shared
ka.appIsInBackground = true
vm.beginBackgroundProcessing()
app.callbacks[0]()
CHECK("release precedes re-arm, exactly one grant remains",
      app.events == ["begin1", "end1", "begin2"] && AIChatViewModel.liveBackgroundTaskCount == 1)
app.callbacks[0]()
CHECK("stale expiry cannot end a replacement", vm.backgroundTaskID.rawValue == 2 && app.events.count == 3)
ka.continuedTaskRunning = true
app.callbacks[1]()
app.callbacks[1]()
CHECK("continued task wins over playing audio and releases only once",
      app.events == ["begin1", "end1", "begin2", "end2"] && AIChatViewModel.liveBackgroundTaskCount == 0
      && vm.backgroundTaskID == .invalid && vm.stops == 0 && BackgroundInterruptionTracker.shared.count == 0)
ka.continuedTaskRunning = false
vm.beginBackgroundProcessing()
app.refuse = true
app.callbacks[2]()
CHECK("refused replacement never counted as live", app.events.suffix(2) == ["end3", "refused"]
      && AIChatViewModel.liveBackgroundTaskCount == 0 && vm.backgroundTaskID == .invalid)
app.refuse = false
ka.silentAudioIsPlaying = false
vm.beginBackgroundProcessing()
app.callbacks[3]()
CHECK("dead audio stops once and marks only in-flight blocks",
      vm.stops == 1 && BackgroundInterruptionTracker.shared.count == 1
      && vm.messages[0].blocks.map(\.wasBackgroundSuspended) == [true, true, false]
      && ContinuedRunHintStore.blockIds == [3] && app.events.suffix(2) == ["begin4", "end4"])

ka.silentAudioIsPlaying = true
let rapid = AIChatViewModel()
rapid.beginBackgroundProcessing()
app.expireLatest()
app.callbacks[4]() // stale generation must not affect the streak
app.expireLatest()
CHECK("two quick expirations can re-arm", rapid.stops == 0 && rapid.backgroundTaskID.rawValue == 7)
app.expireLatest()
app.expireLatest() // replay the stopped generation
CHECK("third rapid expiry suspends once even with audio playing, releasing the last grant",
      rapid.stops == 1 && rapid.backgroundTaskID == .invalid && rapid.backgroundTaskGeneration == nil
      && app.events.suffix(6) == ["begin5", "end5", "begin6", "end6", "begin7", "end7"]
      && BackgroundInterruptionTracker.shared.count == 2 && AIChatViewModel.liveBackgroundTaskCount == 0
      && rapid.messages[0].blocks.map(\.wasBackgroundSuspended) == [true, true, false])

let reset = AIChatViewModel()
reset.beginBackgroundProcessing()
app.expireLatest()
app.expireLatest()
app.expireLatest(after: 15)
app.expireLatest()
app.expireLatest()
CHECK("a grant lasting at least 15s clears the streak", reset.stops == 0 && reset.backgroundTaskID != .invalid)
ka.appIsInBackground = false
ka.appIsInBackground = true
app.expireLatest()
app.expireLatest()
CHECK("a foreground visit resets the previous cycle's streak", reset.stops == 0 && reset.backgroundTaskID != .invalid)
ka.continuedTaskRunning = true
app.expireLatest()
CHECK("continued processing still wins on the third fast expiry",
      reset.stops == 0 && reset.backgroundTaskID == .invalid && AIChatViewModel.liveBackgroundTaskCount == 0)

ka.backgroundSpeakEnabled = false
ka.setEnhancedBackgroundFromConfig(false)
ka.setEnhancedBackgroundFromConfig(true)
CHECK("config revert restores only the master and preserves explicit speech opt-out",
      ka.enhancedBackgroundEnabled && !ka.backgroundSpeakEnabled && !BackgroundKeepAliveManager().backgroundSpeakEnabled
      && testDefaults.object(forKey: "backgroundSpeakEnabled") as? Bool == false)
ka.enhancedBackgroundEnabled = false
ka.enhancedBackgroundEnabled = true
CHECK("the Settings master still enables speech", ka.enhancedBackgroundEffective)
testDefaults.removePersistentDomain(forName: suite)
exit(fails == 0 ? 0 : 1)
"""#

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bka-audio-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
let src = tmp.appendingPathComponent("main.swift"), bin = tmp.appendingPathComponent("h").path
try? harness.write(to: src, atomically: true, encoding: .utf8)
let (cc, ccOut) = run("/usr/bin/env", ["swiftc", src.path, "-o", bin])
check("both blocks compile standalone", cc == 0)
if cc != 0 { print(ccOut) } else {
    let (status, out) = run(bin, [])
    print(out, terminator: "")
    check("decision / classification checks all pass", status == 0 && !out.contains("FAIL "))
}

print("[6] source guards")
check("the 5 s background timer checks the audio before anything else",
      manager.contains("self?.reviveSilentAudioIfDead(source: \"watchdog\")\n                self?.updateLiveActivityIfNeeded(source: \"bgAudioTimer\")"))
check("the engine's own stop signal is observed",
      manager.contains("NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)")
      && manager.contains("engine === self.audioEngine") && manager.contains("self?.reviveSilentAudioIfDead(source: \"engineConfigChange\")"))
check("route change / secondary-audio hint still go through the same check",
      manager.contains("        reviveSilentAudioIfDead(source: source)\n    }"))
let revive = between(manager, "func reviveSilentAudioIfDead(source: String) -> Bool {", "func handleAudioInterruptionEnded()") ?? ""
check("revive is decided by SilentAudioWatchdog on the engine's real state",
      revive.contains("SilentAudioWatchdog.decide(wantsKeepAlive: wantsKeepAlive, markedActive: silentAudioActive,")
      && revive.contains("engineRunning: silentAudioIsPlaying)")
      && manager.contains("audioEngine?.isRunning == true && silentPlayerNode?.isPlaying == true")
      && revive.contains("startSilentAudio(reason: \"\\(source)Reclaim\")"))
let start = between(manager, "func startSilentAudio(reason:", "try engine.start()") ?? ""
let wait = between(start, "await coordinator.beginAndAwait(.backgroundKeepAlive, timeout: 0.4)", "self.startSilentAudioEngine()") ?? ""
let coordinator = source("Providers/Voice/AudioSessionCoordinator.swift")
let asyncApply = between(coordinator, "func beginAndAwait(", "private func beginInternal(") ?? ""
check("silent audio suspends without blocking the main actor and uses the queue's error snapshot",
      !start.contains("beginAndWait(") && !asyncApply.contains(".wait(")
      && asyncApply.contains("withCheckedContinuation") && asyncApply.contains("Self.sessionQueue.async")
      && asyncApply.contains("let error = Self.lastApplyError") && asyncApply.contains(".now() + timeout"))
let wanted = between(manager, "private var wantsSilentAudioStart:", "func startSilentAudio(reason:") ?? ""
check("only the current, still-wanted generation can start the engine",
      wait.contains("self.silentAudioActivation?.generation == generation")
      && wait.contains("guard !Task.isCancelled, self.wantsSilentAudioStart")
      && wanted.contains("isActive && enhancedBackgroundEffective && appIsInBackground")
      && wanted.contains("silentAudioSuspendCount == 0") && wanted.contains("!pendingForegroundTransition")
      && manager.contains("activation.task.cancel()"))
check("timeouts and session failures retry before touching the engine",
      wait.contains("guard result.applied, result.error == nil, !coordinator.isCapturing")
      && wait.contains("self.scheduleSilentAudioActivationRetry()\n                return"))
let config = source("Shared/Config/ConfigRegistry+Builtins.swift")
check("the registry uses the independent master writer",
      (between(config, "path: \"background.enhanced\"", "path: \"background.continuedProcessing\"") ?? "")
        .contains("BackgroundKeepAliveManager.shared.setEnhancedBackgroundFromConfig(enabled)"))
check("foreground reassertion respects the manager's debounce and mixed audio profile",
      source("PsycheApp.swift").contains("preserveKeepAlive: keepAlive.silentAudioActive || keepAlive.stopDebouncePending")
      && coordinator.contains("if !preserveKeepAlive { active.remove(.backgroundKeepAlive) }")
      && coordinator.contains("return (.playback, .default, [.mixWithOthers])"))
let retry = between(manager, "func scheduleSilentAudioActivationRetry()", "private func cancelSilentAudioActivation()") ?? ""
check("failed starts release their intent and retain one recovery watchdog",
      retry.contains("AudioSessionCoordinator.shared.end(.backgroundKeepAlive)")
      && retry.contains("guard pendingAudioActivationRetry == nil")
      && retry.contains("if audioUpdateTimer == nil { startAudioUpdateTimer() }")
      && revive.contains("silentAudioActivationRetries >= Self.maxActivationRetries && source != \"watchdog\""))
let status = between(bgTask, "func startBackgroundStatusTimer()", "func stopBackgroundStatusTimer()") ?? ""
check("a re-arm keeps the same 5s timer even when time is unlimited",
      status.contains("guard backgroundStatusTimer == nil") && status.contains("withTimeInterval: 5.0")
      && !status.contains("self.backgroundStatusTimer = nil"))
check("a continued task skipped in the background is asked for again in the foreground",
      manager.contains("continuedAwaitingForeground = true\n            return")
      && manager.contains("if self?.continuedAwaitingForeground == true {\n                    self?.evaluateContinuedProcessing(caller: \"didBecomeActive\")")
      && !manager.contains("app not in the foreground\")\n            continuedUnavailableThisRun = true"))
check("the heartbeat records the keep-alive state and the report uses it",
      reporter.contains("\"keepAlive\": BackgroundKeepAliveManager.shared.keepAliveHeartbeat,")
      && reporter.contains("BackgroundKillClassifier.keepAliveLost(heartbeat?[\"keepAlive\"] as? [String: Any])")
      && reporter.contains("BackgroundKillClassifier.heartbeatLine(hb[\"keepAlive\"] as? [String: Any])"))
// CPU-limit kills keep their precedence over the new class.
let cpuAt = reporter.range(of: "Background CPU limit kill (possible)")?.lowerBound ?? reporter.endIndex
let lostAt = reporter.range(of: "BackgroundKillClassifier.keepAliveLost(heartbeat")?.lowerBound ?? reporter.startIndex
check("CPU-limit classification still comes first", cpuAt < lostAt)

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
