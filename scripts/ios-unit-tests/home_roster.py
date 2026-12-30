"""Run the production Home ordering and status projections with offline Swift."""
from pathlib import Path
import subprocess
import tempfile

IOS = Path(__file__).resolve().parents[2] / "src/ios"
HOME = IOS / "Views/ContentView"


def section(path, start, end):
    source = path.read_text(encoding="utf-8")
    first = source.index(start)
    return source[first:source.index(end, first)]


# Only the adjacent SwiftUI presentation and database APIs need to be left out.
types = "import Foundation\n"
types += section(HOME / "ContentView+Layout.swift", "enum HomeFilterKind:", "    var portraitActivity:") + "}\n"
types += section(IOS / "Agent/Chat/ChatStore+Search.swift", "enum SearchKeywords", "// END searchKeywords")
types += "\nenum HomeSessionIndex {\n"
types += section(IOS / "Agent/Chat/ChatStore+SessionList.swift", "    struct DirectPreview:", "    let newestUpdate:")
types += "}\n"

checks = r"""
func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

let a = BotProfile(id: "a", name: "Alpha", roleSummary: "test", activeSessionId: "active", updatedAt: date(5))
let b = BotProfile(id: "b", name: "Beta", roleSummary: "test", updatedAt: date(10))
let main = BotProfile(id: "main", name: "Chief", isMain: true, updatedAt: date(2))
let pin = BotProfile(id: "p", name: "Pinned", roleSummary: "test", pinnedAt: date(3), updatedAt: date(8))
let room = BotRoom(id: "a", name: "Group", topic: "test", memberBotIds: ["a", "b"], updatedAt: date(7))
let star = BotRoom(id: "s", name: "Star", pinnedAt: date(4))
let bots = [b, main, pin, a]
let rooms = [star, room]

func roster(_ time: Int, _ search: String? = nil, _ filter: HomeFilterKind? = nil,
            _ snapshot: HomeStatusSnapshot = HomeStatusSnapshot()) -> HomeRoster {
    HomeRoster(bots: bots, rooms: rooms, snapshot: snapshot, filter: filter, search: search,
               timestamp: { $0.id == a.id ? date(time) : $0.updatedAt })
}

let initial = roster(5)
precondition(initial.stars.map(\.id) == ["bot:main", "room:s", "bot:p"])
precondition(initial.rows.map(\.id) == ["bot:b", "room:a", "bot:a"])
precondition(roster(7).rows.map(\.id) == ["bot:b", "bot:a", "room:a"])
precondition(roster(10).rows.map(\.id) == ["bot:a", "bot:b", "room:a"])
let search = roster(5, "test", .failed)
precondition(search.stars.isEmpty && search.rows.map(\.id) == ["bot:b", "bot:p", "bot:a", "room:a"])

// The fast path must match a full rebuild, including ties and the search partition.
for query: String? in [nil, "test", "Alpha", "missing"] {
    for old in 4...11 {
        let before = roster(old, query)
        for new in 4...11 {
            let ordered = before.isOrdered(searching: query != nil) { $0.id == a.id ? date(new) : $0.updatedAt }
            precondition(ordered == (before == roster(new, query)))
        }
    }
}

func preview(_ text: String, locks: Set<String> = []) -> HomeDirectMessage {
    HomeDirectMessage(bot: a, activeDate: date(6),
                      preview: .init(sessionID: "previous", text: text, updatedAt: date(9)), protected: locks)
}
precondition(preview("one") != preview("two"))
precondition(preview("one").timestamp == date(9))
precondition(preview("one", locks: ["other"]) == preview("one"))
precondition(preview("one", locks: ["active"]) == preview("two", locks: ["previous"]))
precondition(preview("one", locks: ["previous"]).hidden && preview("one", locks: ["active"]).text == nil)
precondition(HomeDirectMessage(bot: a, activeDate: date(6), preview: nil, protected: []).timestamp == date(6))
precondition(HomeDirectMessage(bot: a, activeDate: nil, preview: nil, protected: []).timestamp == a.updatedAt)

func status(_ signals: HomeTrackerSignals, asks: Set<String> = [], approvals: Set<String> = [],
            speakers: [String: String] = [:]) -> HomeStatusSnapshot {
    signals.snapshot(bots: bots, rooms: rooms, sessionIDsByBot: ["a": ["saved"]],
                     routineBotIDs: ["a"], routineRoomIDs: ["a"], persistedFailures: ["saved"],
                     pendingAsks: asks, pendingApprovals: approvals, activeRounds: [], speakers: speakers)
}
let idle = HomeTrackerSignals()
func capture(_ name: String, owner: String = "a") -> HomeTrackerSignals {
    HomeTrackerSignals.capture(active: ["new"], delegating: [], scheduled: [], failed: [],
                               owner: { _ in owner }, toolName: { $0 == "new" ? name : "user_ask" })
}
let live = capture("read_file")
precondition(live == capture("shell") && live == capture("user_ask_extra"))
precondition(live != capture("read_file", owner: "b"))
precondition(live.asking.isEmpty && live.liveBots == ["new": "a"])
precondition(status(idle).status(for: a) == .failed && status(idle).status(for: room) == .scheduled)
precondition(status(live).status(for: a) == .working)
precondition(status(live, approvals: ["a"]).status(for: a) == .needsReply)
precondition(status(live, asks: ["active"]).status(for: a) == .needsReply)
precondition(status(idle, speakers: ["a": "b"]).status(for: b) == .working)
precondition(status(idle, speakers: ["a": "b"]).status(for: room) == .working)
let worker = BotRoom.sessionId(roomId: room.id, botId: b.id)
precondition(status(idle, asks: [worker], speakers: ["a": "b"]).status(for: room) == .needsReply)
let asking = capture("  extension__USER_ASK\n")
precondition(asking != live && asking == capture("user_ask"))
precondition(status(asking).status(for: a) == .needsReply)
precondition(roster(5, nil, .working, status(live)).rows.map(\.id) == ["bot:a"])
precondition(roster(5, nil, .working, status(asking)).rows.isEmpty)

for filter in [nil] + HomeFilterKind.allCases.map(Optional.some) {
    for old in HomeFilterKind.allCases {
        for new in HomeFilterKind.allCases {
            let changed = HomeRoster.membershipChanged(from: old, to: new, filter: filter,
                                                       searching: false, starred: false)
            let wasVisible = filter == nil || old == filter
            let nowVisible = filter == nil || new == filter
            precondition(changed == (wasVisible != nowVisible))
            precondition(!HomeRoster.membershipChanged(from: old, to: new, filter: filter,
                                                        searching: true, starred: false))
            precondition(!HomeRoster.membershipChanged(from: old, to: new, filter: filter,
                                                        searching: false, starred: true))
        }
    }
}
var recent = room
recent.activities = [BotRoomActivityEntry(botId: a.id, activity: .waitingOnYou, at: 100)]
let fresh = HomeStatusSnapshot(rooms: [recent], now: date(280))
precondition(fresh.status(for: a) == .needsReply && fresh.status(for: recent) == .needsReply)
precondition(fresh.nextActivityChange > 280 && fresh.nextActivityChange < 281)
precondition(HomeStatusSnapshot(rooms: [recent], now: date(281)).status(for: a) == .idle)
recent.activities.append(BotRoomActivityEntry(botId: a.id, activity: .idle, at: 110))
precondition(HomeStatusSnapshot(rooms: [recent], now: date(120)).nextActivityChange == .infinity)
recent.activities.append(BotRoomActivityEntry(botId: b.id, activity: .noSignal, at: 130))
let future = HomeStatusSnapshot(rooms: [recent], now: date(120))
precondition(future.nextActivityChange == 125 && future.status(for: b) == .idle)
let failed = HomeStatusSnapshot(rooms: [recent], now: date(125))
precondition(failed.status(for: b) == .failed && failed.nextActivityChange == Double(310).nextUp)
precondition(HomeStatusSnapshot(rooms: [recent], now: date(311)).status(for: recent) == .idle)
print("Home roster ordering, filtering, preview privacy, status and deduplication passed")

@MainActor
func checkActivityRefresh() async throws {
    let foreground = Notification.Name("HomeRosterTest.foreground")
    let freshness = HomeStatusSnapshot.defaultActivityFreshness
    let start = Date()
    var group = room
    group.activities = [BotRoomActivityEntry(botId: a.id, activity: .working,
                                             at: start.timeIntervalSince1970 - freshness + 0.1)]
    var clockOverride: Date?
    var snapshot = HomeStatusSnapshot(rooms: [group], now: start)
    var calls = 0
    var trigger: HomeActivityRefresh? = HomeActivityRefresh(foreground: foreground) {
        calls += 1
        snapshot = HomeStatusSnapshot(rooms: [group], now: clockOverride ?? Date())
    }
    func assertRows(_ filter: HomeFilterKind, visible: Bool) {
        let result = HomeRoster(bots: [a], rooms: [group], snapshot: snapshot, filter: filter,
                                search: nil, timestamp: { $0.updatedAt })
        precondition(result.rows.map(\.id) == (visible ? ["room:a", "bot:a"] : []))
        precondition(snapshot.status(for: a) == (visible ? filter : .idle))
        precondition(snapshot.status(for: group) == (visible ? filter : .idle))
    }
    func waitForRefresh(_ count: Int) async throws {
        for _ in 0..<200 where calls < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(calls == count)
    }

    // Keep the roster quiet. Its real one-shot deadline must clear both entries.
    assertRows(.working, visible: true)
    trigger?.schedule(at: snapshot.nextActivityChange)
    try await waitForRefresh(1)
    assertRows(.working, visible: false)
    precondition(snapshot.nextActivityChange == .infinity)

    // Simulate resuming after the freshness window while the timer is still asleep.
    let background = Date()
    group.activities = [BotRoomActivityEntry(botId: a.id, activity: .waitingOnYou,
                                             at: background.timeIntervalSince1970)]
    snapshot = HomeStatusSnapshot(rooms: [group], now: background)
    assertRows(.needsReply, visible: true)
    trigger?.schedule(at: snapshot.nextActivityChange)
    clockOverride = background.addingTimeInterval(freshness + 1)
    NotificationCenter.default.post(name: foreground, object: nil)
    try await waitForRefresh(2)
    assertRows(.needsReply, visible: false)

    // Replacing a deadline and stopping observation must both cancel pending work.
    let soon = Date().timeIntervalSince1970 + 0.05
    trigger?.schedule(at: soon)
    trigger?.schedule(at: .infinity)
    try await Task.sleep(for: .milliseconds(100))
    precondition(calls == 2)
    trigger?.schedule(at: Date().timeIntervalSince1970 + 0.05)
    let released = { [weak trigger] in trigger == nil }
    trigger = nil
    NotificationCenter.default.post(name: foreground, object: nil)
    try await Task.sleep(for: .milliseconds(100))
    precondition(released() && calls == 2)
}
try await checkActivityRefresh()
print("Home activity expiration, foreground recovery and cancellation passed")
"""

with tempfile.TemporaryDirectory() as directory:
    tmp = Path(directory)
    main = tmp / "main.swift"
    main.write_text(types + checks, encoding="utf-8")
    models = [IOS / "Agent/Bots" / (name + ".swift") for name in
              ("BotModels", "BotPeerRoster", "BotRoomEngine", "BotRoomModels")]
    binary = tmp / "home-roster"
    subprocess.run(["swiftc", *models, HOME / "HomeRoster.swift", HOME / "HomeStatusResolver.swift",
                    main, "-o", binary], check=True, timeout=120)
    subprocess.run([binary], check=True, timeout=30)
