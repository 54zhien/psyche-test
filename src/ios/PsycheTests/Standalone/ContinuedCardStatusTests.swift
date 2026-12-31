#!/usr/bin/env swift
// [T-bka-continued-card-status] The iOS 26 continued-processing card (the
// system banner shown while a run holds the app in the background) says what
// the run is doing, like the Live Activity: "Thinking deeply…", "Replying…",
// or the tool and its title, with the session count when several run. Task
// Status Privacy keeps the old content-free text.
//
//   [1] subtitle rules (ContinuedCardStatus compiled standalone)
//   [2] source guards: privacy branch, newest active session, thinking is
//       reported to the tracker, Always On names it, strings localized
//
// Run: swift ContinuedCardStatusTests.swift   (needs swiftc)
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

let bkaSplit = ["BackgroundKeepAliveManager.swift", "BackgroundKeepAliveManager+Setup.swift", "BackgroundKeepAliveManager+LocationAndEvaluate.swift", "BackgroundKeepAliveManager+Notifications.swift", "BackgroundKeepAliveManager+LocationSession.swift", "BackgroundKeepAliveManager+SilentAudio.swift", "BackgroundKeepAliveManager+LiveActivity.swift", "BackgroundInterruptionTracker.swift", "BackgroundInterruptionBanner.swift", "BackgroundTaskNotificationID.swift", "BackgroundKeepAliveManager+ContinuedProcessing.swift", "UserAttention.swift", "BackgroundKeepAliveManager+DebugProfile.swift", "Watchdogs.swift", "ContinuedCardStatus.swift"]
let bka = bkaSplit.map { source("Agent/Background/" + $0) }.joined(separator: "\n")
guard let block = between(bka, "// BEGIN ContinuedCardStatus", "// END ContinuedCardStatus"),
      let modes = between(bka, "extension BackgroundKeepAliveManager {\n    enum ContinuedMode", "    /// [T-bka-loc-pulse]"),
      let wanted = between(bka, "    var continuedWanted: Bool {", "    /// What the system's task card shows."),
      let settings = between(bka, "    enum BackgroundSurvivalTier", "    /// User switch for the agent-progress"),
      let speech = between(bka, "    @Published var backgroundSpeakEnabled", "    /// When enabled, posts local notifications") else {
    print("❌ ContinuedCardStatus block not found"); exit(1)
}

print("[1] subtitle rules")
// Exercise the production settings and mode resolution against an isolated
// defaults domain. These probes must never write the developer's settings.
let preferences = """
    enum BackgroundSurvivalTier\(settings)
    var backgroundSpeakEnabled\(speech)
    enum ContinuedMode\(modes)
    var continuedWanted: Bool {\(wanted)
"""
    .replacingOccurrences(of: "@Published ", with: "")
    .replacingOccurrences(of: "UserDefaults.standard", with: "defaultsForTest")
let harness = """
import Foundation
\(block)
let suite = "ContinuedCardStatusTests." + UUID().uuidString
let defaultsForTest = UserDefaults(suiteName: suite)!
final class BackgroundKeepAliveManager {
    enum Auth { case notDetermined, authorizedAlways, authorizedWhenInUse }
    var locationAuthStatus = Auth.notDetermined
    static let locationKeepAliveUsed = true
    static let continuedPreferredKey = "continuedProcessingPreferred"
    var continuedTask: Int?
    var continuedTaskRunning: Bool { continuedTask != nil }
    var appIsInBackground = false, silentAudioIsPlaying = false, locationUpdating = false
    var liveUpdatesTask: Int?
    func evaluateContinuedProcessing(caller: String) {}
    func stopSilentAudio(reason: String) {}
    \(preferences)
}
var fails = 0
func CHECK(_ l: String, _ c: Bool) { print(c ? "  ✅ \\(l)" : "  ❌ \\(l)"); if !c { fails += 1 } }
// Fake localization: mark every lookup so the test sees which key was used.
let L: (String) -> String = { "<\\($0)>" }
func T(_ n: String, _ s: String) -> String { ContinuedCardStatus.text(toolName: n, toolStatus: s, localize: L) }
CHECK("no tool yet: Working", T("", "") == "<Working…>")
CHECK("thinking", T("thinking", "") == "<Thinking deeply…>")
CHECK("reply: the 'streaming' token never shows", T("text", "streaming") == "<Replying…>")
CHECK("known tool + title", T("shell_execute", "Build the project") == "<Shell> · Build the project")
CHECK("known tool, no title", T("browser_use", "") == "<Browser>")
CHECK("unknown tool shows its title alone", T("web_search", "Apple Q4 results") == "Apple Q4 results")
CHECK("unknown tool, no title: Working", T("web_search", " ") == "<Working…>")
CHECK("multi-line title is one line", T("file_edit", "a\\nb") == "<Edit File> · a b")
let long = String(repeating: "x", count: 100)
CHECK("long title cut with an ellipsis", T("file_read", long) == "<Read File> · " + String(repeating: "x", count: 60) + "…")
CHECK("one session: status alone", ContinuedCardStatus.subtitle(status: "S", sessionCount: 1, localize: L) == "S")
CHECK("several sessions: count prefix", ContinuedCardStatus.subtitle(status: "S", sessionCount: 3, localize: { $0 }) == "3 sessions · S")
typealias Manager = BackgroundKeepAliveManager
let fresh = Manager()
CHECK("new installs use audio without enabling location or a system card",
      fresh.enhancedBackgroundEffective && !fresh.locationTrackingEnabled && !fresh.continuedWanted
      && Manager.continuedMode == .fallback && fresh.survivalTier == .extended(location: false, audio: true))
fresh.appIsInBackground = true
CHECK("lost playback alone does not request a fallback card", !fresh.continuedWanted && fresh.survivalTier == .short)
defaultsForTest.set(false, forKey: "backgroundSpeakEnabled")
let speechOff = Manager()
speechOff.enhancedBackgroundEnabled = true
CHECK("initialization and repeated true preserve speech opt-out",
      !speechOff.backgroundSpeakEnabled && speechOff.continuedWanted && speechOff.survivalTier == .short)
speechOff.locationAuthStatus = .authorizedWhenInUse
CHECK("location permission alone does not enable tracking", speechOff.survivalTier == .short)
speechOff.locationTrackingEnabled = true
CHECK("authorized location with fallback", speechOff.survivalTier == .extended(location: true, audio: false))
speechOff.appIsInBackground = true
CHECK("a background location leg is not live before arming", speechOff.survivalTier == .short)
speechOff.liveUpdatesTask = 1
CHECK("the armed location stream counts", speechOff.survivalTier == .extended(location: true, audio: false))
defaultsForTest.set(true, forKey: Manager.continuedPreferredKey)
CHECK("preferred request alone does not displace location", Manager.continuedMode == .preferred
      && speechOff.continuedWanted && !speechOff.continuedReplacesLocation)
speechOff.continuedTask = 1
CHECK("running preferred task displaces location without claiming audio",
      speechOff.continuedReplacesLocation && speechOff.survivalTier == .extended(location: false, audio: false))
speechOff.enhancedBackgroundEnabled = false
let disabled = Manager()
CHECK("explicit false for both survives a reload", !disabled.enhancedBackgroundEnabled && !disabled.backgroundSpeakEnabled)
disabled.enhancedBackgroundEnabled = true
CHECK("off to on re-enables silent audio", disabled.enhancedBackgroundEffective && disabled.continuedWanted)
defaultsForTest.set("off", forKey: Manager.continuedModeKey)
#if DEBUG
CHECK("debug override precedes preference", Manager.continuedMode == .off && !disabled.continuedWanted)
defaultsForTest.set(false, forKey: Manager.continuedPreferredKey)
defaultsForTest.set("preferred", forKey: Manager.continuedModeKey)
CHECK("debug preferred overrides fallback", disabled.continuedWanted)
#else
CHECK("release ignores debug overrides", Manager.continuedMode == .preferred)
defaultsForTest.set(false, forKey: Manager.continuedPreferredKey)
#endif
defaultsForTest.set("unknown", forKey: Manager.continuedModeKey)
CHECK("unknown mode honors preference", Manager.continuedMode == .fallback && !disabled.continuedWanted)
disabled.enhancedBackgroundEnabled = false
CHECK("master off with speech on still uses fallback", disabled.backgroundSpeakEnabled && disabled.continuedWanted)
defaultsForTest.removePersistentDomain(forName: suite)
exit(fails == 0 ? 0 : 1)
"""
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("card-status-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
let src = tmp.appendingPathComponent("main.swift"), bin = tmp.appendingPathComponent("h").path
try? harness.write(to: src, atomically: true, encoding: .utf8)
for flags in [[], ["-D", "DEBUG"]] {
    let (cc, ccOut) = run("/usr/bin/env", ["swiftc"] + flags + [src.path, "-o", bin])
    check("status and preferences compile standalone \(flags)", cc == 0)
    if cc != 0 { print(ccOut); continue }
    let (status, out) = run(bin, [])
    print(out, terminator: "")
    check("status and preference checks all pass", status == 0 && !out.contains("❌"))
}

print("[2] source guards")
let card = between(bka, "private func continuedCardText()", "var continuedTaskRunning") ?? ""
check("privacy keeps the content-free copy", card.contains("if liveActivityPrivacyMode {")
      && card.contains("AppLocalized(\"1 session running, please don't stop\")"))
check("status comes from the most recently active running session",
      card.contains(".filter { tracker.activeSessions.contains($0.key) }")
      && card.contains(".max { $0.value.lastActivity < $1.value.lastActivity }"))
check("submit and every tick use the same text",
      bka.components(separatedBy: "continuedCardText()").count - 1 >= 3)
let sse = source("Agent/Chat/AIChatViewModel+SSEStream.swift")
let background = source("Agent/Chat/AIChatViewModel+BackgroundTask.swift")
check("background status reports thinking without exposing private reasoning deltas",
      background.contains("case .thinking: toolName = \"thinking\"")
      && background.contains("updateToolInfo(sessionId: sid, toolName: toolName, toolStatus: desc)")
      && (between(sse, "case .thinkingDelta:\n", "case .reasoningContent(") ?? "").contains("continue"))
check("both location paths use the same authorization and preference gate",
      bka.contains("let shouldRun = shouldRunBackgroundLocation")
      && bka.contains("let shouldUpdate = shouldRunBackgroundLocation")
      && bka.contains("isActive && locationKeepAliveEnabled && appIsInBackground && backgroundLocationArmed"))
let enable = between(bka, "let keepAlive = BackgroundKeepAliveManager.shared", "Text(\"Enable\")") ?? ""
check("the banner directly enables both switches and keeps a separate settings action",
      enable.contains("keepAlive.enhancedBackgroundEnabled = true")
      && enable.contains("keepAlive.backgroundSpeakEnabled = true")
      && enable.contains("tracker.dismiss()") && !enable.contains("showSettings = true")
      && bka.contains("showSettings = true"))
let overlay = source("Views/Chat/AlwaysOnOverlay.swift")
check("Always On names thinking too", overlay.contains("if s.toolName == \"thinking\" { return AppLocalized(\"Thinking deeply…\") }"))
let catalog = source("Localizable.xcstrings")
for key in ["Thinking deeply…", "Replying…", "Working…", "Shell", "Read File", "Write File", "Edit File", "Read Image",
            "Browser", "Memory", "Code", "%lld sessions · %@"] {
    guard let entry = between(catalog, "\"\(key)\" : {", "\n    },") else { check("localized: \(key)", false); continue }
    check("localized zh-Hans + zh-Hant: \(key)", entry.contains("\"zh-Hans\"") && entry.contains("\"zh-Hant\""))
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
