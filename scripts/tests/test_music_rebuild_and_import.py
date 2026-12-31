"""Exercise the Swift rebuild cursor and import model with a local MusicKit double."""
from pathlib import Path
import subprocess
import tempfile
import unittest


CHAT = Path(__file__).resolve().parents[2] / "src/ios/Views/Chat"


def source(path):
    return (CHAT / path).read_text(encoding="utf-8")


def section(text, start, end):
    first = text.index(start)
    return text[first:text.index(end, first)]


rebuild = source("Music/LocalMusicRebuild.swift")
cloud = source("Music/MusicCloudLibrary.swift")
review = source("Music/LocalMusicReviewView.swift")
view = source("MusicLibraryImportView.swift")
model = section(view, "@MainActor", "    func append(") + section(
    view, "    private func record(", "struct MusicLibraryImportView:")

# Keep the actual request boundary, order checks, disk transactions, restore loop,
# selection/index logic and submit task. Only use a temporary journal, never app data.
fixture = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

func AppLocalized(_ key: String) -> String { key }
enum MusicProblem: Error { case changed, unavailable, uncertain, interrupted }
enum Fixture {
    static let file = URL(fileURLWithPath: "playlist-entries-v1.json")
    static var outcome = CommandLine.arguments[1]
    static var posts = 0, verifiedBeforeReset = 0
    static var order = ["11"]
    static var library = [Song]()
    static var writes = [String]()
}

@MainActor final class LibraryReviewTicket {
    var cancelled = false, committing = false
    let approval = UUID()
    func checkMusicAccess() throws {
        try Task.checkCancellation()
        if Fixture.outcome == "cancelBefore",
           case .recoverable(let log) = MusicRebuildJournal.read(), log.issued, log.appendNotApplied == nil {
            // Cancel immediately before makeRequest's final cancellation check.
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    func consumeMusicConfirmation(_ id: UUID) throws {
        guard id == approval else { throw MusicProblem.interrupted }
    }
    func beginMusicWrite() throws { precondition(!committing); committing = true }
    func endMusicWrite() { committing = false }
    func record(_ message: String, success: Bool) {}
}

''' + section(rebuild, "enum MusicRebuildIssue:", "    private static func location()") + r'''
    private static func location() throws -> URL { Fixture.file }
''' + section(rebuild, "    fileprivate static func read()", "extension LocalMusicLibrary") + r'''
struct MusicDataResponse {
    let urlResponse: HTTPURLResponse
    let data = Data()
}
struct MusicDataRequest {
    struct Error: Swift.Error { let status: Int }
    let urlRequest: URLRequest
    func response() async throws -> MusicDataResponse {
        if urlRequest.url?.path == "/v1/me/library" {
            let query = URLComponents(url: urlRequest.url!, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(urlRequest.httpMethod == "POST" && query.first?.name == "ids[songs]")
            Fixture.posts += 1
            if Fixture.outcome.hasPrefix("batch"), let status = Int(Fixture.outcome.dropFirst(5)) {
                throw Error(status: status)
            }
            if Fixture.outcome == "partial" { throw Error(status: 400) }
            for id in query[0].value!.split(separator: ",") {
                if Fixture.outcome == "ignored202" && id == "B" { continue }
                try await MusicLibrary.shared.add(Song(id: String(id)))
            }
            return MusicDataResponse(urlResponse: HTTPURLResponse(url: urlRequest.url!, statusCode: 202,
                                                                   httpVersion: nil, headerFields: nil)!)
        }
        guard case .recoverable(let log) = MusicRebuildJournal.read() else { fatalError() }
        precondition(log.issued && log.appendNotApplied == nil && urlRequest.httpMethod == "POST")
        Fixture.posts += 1
        switch Fixture.outcome {
        case "timeout": throw URLError(.timedOut)
        case "disconnect": throw URLError(.networkConnectionLost)
        case "cancelInFlight": throw CancellationError()
        case "decode": throw CocoaError(.coderReadCorrupt)
        case "401": throw Error(status: 401)
        case "unverified": throw Error(status: 403)
        case "ok": Fixture.order.append("22")
        default: break
        }
        let status = Int(Fixture.outcome) ?? 204
        return MusicDataResponse(urlResponse: HTTPURLResponse(url: urlRequest.url!, statusCode: status,
                                                               httpVersion: nil, headerFields: nil)!)
    }
}
enum MusicCloudLibrary {
''' + section(cloud, "    private static func endpoint(", "    static func children(") + section(
    cloud, "    struct AppendNotApplied:", "    static func verifyEmptyFolder(") + r'''
    private static func linkedProducts(_ ids: [String], kind: String) async throws -> Set<String> {
        fatalError("unexpected non-song lookup")
    }
''' + section(cloud, "    enum AdditionStatus:", "    static func appendTracks(") + r'''
    static func playlistOrder(id: String, name: String) async throws -> [String] {
        if case .recoverable(let log) = MusicRebuildJournal.read(), log.appendNotApplied == true {
            precondition(log.issued)
            if Fixture.outcome == "unverified" { return ["99"] }
            Fixture.verifiedBeforeReset += 1
        }
        return Fixture.order
    }
}
struct MPMediaPlaylist {
    struct Item { let persistentID: UInt64; let playbackStoreID: String }
    var items: [Item] { Fixture.order.map { Item(persistentID: UInt64($0)!, playbackStoreID: $0) } }
    var count: Int { items.count }
}
enum Action { case reorder }
func PSLocalPlaylistSubmit(_ p: MPMediaPlaylist, _ action: Action, _ text: String, _ set: IndexSet,
                           _ index: UInt, _ expected: [NSNumber]) -> Bool { fatalError("unexpected move") }
actor LocalMusicLibrary {
    private func localPlaylist(_ list: LocalMusicRebuild.List) throws -> MPMediaPlaylist { MPMediaPlaylist() }
    private func absent(_ snapshot: LocalMusicRebuild) throws -> Bool { true }
    private func verifyRemoval(_ snapshot: LocalMusicRebuild, ticket: LibraryReviewTicket) async throws {}
''' + section(rebuild, "    func pendingRebuild(", "    func checkRebuildAccess(") + section(
    rebuild, "    func discardRebuild(", "    private func rebuildDatabase(") + section(
    rebuild, "    func resumeRebuild(", "    private func localPlaylist(") + section(
    rebuild, "    private func matches(", "    private func absent(") + section(
    rebuild, "    private func verifyOrder(", "    private func verifyRemoval(").replace(
        "Task.sleep(for: .milliseconds(delay))", "Task.sleep(nanoseconds: UInt64(delay))") + section(
    rebuild, "    private func recordUnappliedAppend(", "#endif") + r'''

typealias MusicItemID = String
extension String { var rawValue: String { self } }
enum MusicCatalogItem {
    case song(Song)
    var value: Song { switch self { case .song(let song): return song } }
    var identifier: String { value.id }
    var resource: String { "songs" }
    var canAddToLibrary: Bool { true }
    func add() async throws { try await MusicLibrary.shared.add(value) }
}
struct Song {
    let id: String
    let isrc: String? = nil, albumTitle: String? = nil, duration: Double? = nil
    let title = "", artistName = "", playParameters: Bool? = true
}
enum MusicImportSource {
''' + section(source("MusicLibraryImport.swift"), "    static func httpStatus(", "    private static func songID(") + r'''
    static func normalized(_ input: String) -> String { input }
    static func authorize() async throws {}
}
enum MusicLibraryService {
    static func all(_ type: Song.Type) async throws -> [Song] { Fixture.library }
}
enum MusicAuthorization { case denied, restricted, authorized; static let currentStatus = Self.authorized }
struct MusicLibrary {
    static let shared = Self()
    @MainActor func add(_ song: Song) async throws {
        if Fixture.outcome == "partial" && song.id == "B" { throw MusicProblem.unavailable }
        Fixture.writes.append(song.id)
        Fixture.library.append(song)
    }
}
''' + section(source("Music/MusicLibraryService.swift"), "struct MusicSongIdentity", "struct MusicPlaylistSnapshot") + section(
    source("MusicLibraryImport.swift"), "struct MusicImportLine:", "enum MusicImportSource") + (
    model.replace("private final class MusicImportModel: ObservableObject", "final class MusicImportModel")
    .replace("@Published ", "")) + r'''

let ticket = LibraryReviewTicket()
let local = LocalMusicLibrary()
let snapshot = LocalMusicRebuild(
    id: UUID(), database: "db", storefront: "us", membership: ["22": "i.22"],
    tracks: [.init(id: 22, product: "22", title: "", artist: "", album: "")],
    lists: [.init(id: 1, cloudID: "p.1", name: "Test",
                  original: [.init(product: "11", retainedID: 11), .init(product: "22", retainedID: nil)])])
let initial = MusicRebuildJournal(snapshot: snapshot, created: Date(timeIntervalSince1970: 1234))

@MainActor func expectFailure(_ work: () async throws -> Void) async {
    do { try await work(); fatalError("unexpected success") } catch {}
}

@MainActor func resume(_ log: MusicRebuildJournal) async throws {
    try await local.resumeRebuild(log, approval: ticket.approval, ticket: ticket)
}

@MainActor func checkImport() async throws {
    let a = Song(id: "A"), b = Song(id: "B")
    let model = MusicImportModel(ticket: ticket, lines: "")
    func preview() async throws {
        model.entries = [a, b].map { MusicImportLine(input: $0.id, options: [$0], selected: true) }
        model.index = try await MusicImportIndex.read()
    }
    func submit() async {
        model.submit(confirmed: model.pending)
        while model.busy != nil { await Task.yield() }
        precondition(!ticket.committing)
    }
    if Fixture.outcome == "ignored202" {
        try await preview()
        await submit()
        precondition(model.imported == ["A"] && model.pendingSync == ["B"] && model.failed.isEmpty)
        precondition(!model.completed && !model.confirmed && model.canSubmit && model.pending.map(\.id) == ["B"])
        precondition(Fixture.posts == 1 && Fixture.writes == ["A"])
        Fixture.outcome = "ok"
        await submit()
        precondition(model.completed && model.confirmed && model.pendingSync.isEmpty)
        precondition(Fixture.posts == 1 && Fixture.writes == ["A", "B"])
        return
    }
    if Fixture.outcome.hasPrefix("batch") {
        try await preview()
        await submit()
        precondition(Fixture.posts == (Fixture.outcome == "batch429" ? 3 : 1))
        precondition(Fixture.writes.isEmpty && model.imported.isEmpty && !model.completed && !model.confirmed)
        if Fixture.outcome == "batch500" { precondition(model.pendingSync == ["A", "B"]) }
        else { precondition(model.failed == ["A", "B"]) }
        return
    }
    if Fixture.outcome == "partial" || Fixture.outcome == "edit" {
        let editFirst = Fixture.outcome == "edit"
        Fixture.outcome = "partial"
        try await preview()
        await submit()
        precondition(model.imported == ["A"] && model.failed == ["B"])
        Fixture.writes = []
        Fixture.library = [] // Previous success removed on another device.
        Fixture.outcome = "ok"
        if editFirst {
            model.edit()
            try await preview()
        } else {
            await submit()
        }
        precondition(model.imported.isEmpty && model.pending.count == 2 && Fixture.writes.isEmpty)
    } else {
        Fixture.library = [a]
        try await preview()
        precondition(model.pending.map(\.id) == ["B"])
        switch Fixture.outcome {
        case "expanded": Fixture.library = []
        case "swapped": Fixture.library = [b]
        case "shrunk": Fixture.library = [a, b]
        default: fatalError()
        }
        await submit()
        precondition(Fixture.writes.isEmpty && !model.completed && !model.confirmed && model.message != nil)
        let expected = Fixture.outcome == "expanded" ? ["A", "B"] : Fixture.outcome == "swapped" ? ["A"] : []
        precondition(model.pending.map(\.id) == expected)
        if expected.isEmpty { precondition(!model.canSubmit); return }
    }
    let approved = model.pending.map(\.id)
    await submit()
    precondition(model.completed && model.confirmed && Fixture.writes == approved)
}

switch Fixture.outcome {
case "expanded", "swapped", "shrunk", "partial", "edit", "ignored202", "batch401", "batch403", "batch429", "batch500":
    try await checkImport()
case "storage":
    precondition(MusicRebuildJournal.read() == .none)
    try Data("{".utf8).write(to: Fixture.file)
    precondition(MusicRebuildJournal.read() == .corrupted)
    await expectFailure { try initial.save(replacing: nil) }
    await expectFailure { try await local.discardRebuild(.corrupted, approval: UUID(), ticket: ticket) }
    var invalid = initial
    invalid.listIndex = 2
    try JSONEncoder().encode(invalid).write(to: Fixture.file)
    precondition(MusicRebuildJournal.read() == .corrupted)
    try await local.discardRebuild(.corrupted, approval: ticket.approval, ticket: ticket)
    precondition(MusicRebuildJournal.read() == .none)
    try initial.save(replacing: nil)
    await expectFailure { try await local.discardRebuild(.corrupted, approval: ticket.approval, ticket: ticket) }
    precondition(MusicRebuildJournal.read() == .recoverable(initial))
    try MusicRebuildJournal.clear(.recoverable(initial))
    try FileManager.default.createDirectory(at: Fixture.file, withIntermediateDirectories: false)
    precondition(MusicRebuildJournal.read() == .temporarilyUnavailable)
    for state in [MusicRebuildJournal.State.corrupted, .temporarilyUnavailable] {
        await expectFailure { try await local.discardRebuild(state, approval: ticket.approval, ticket: ticket) }
    }
    precondition(MusicRebuildJournal.read() == .temporarilyUnavailable)
default:
    try initial.save(replacing: nil)
    await expectFailure { try await Task { try await resume(initial) }.value }
    guard case .recoverable(let saved) = MusicRebuildJournal.read() else { fatalError() }
    let posts = Fixture.outcome == "cancelBefore" ? 0 : 1
    precondition(Fixture.posts == posts && saved.step == 0)
    switch Fixture.outcome {
    case "cancelBefore", "400", "401", "403", "404", "unverified":
        if Fixture.outcome == "unverified" {
            precondition(saved.issued && saved.appendNotApplied == true)
            await expectFailure { try await resume(saved) }
            precondition(Fixture.posts == posts)
        } else {
            precondition(saved == initial && Fixture.verifiedBeforeReset == 1)
        }
        Fixture.outcome = "ok"
        try await resume(saved)
        precondition(Fixture.posts == posts + 1 && Fixture.verifiedBeforeReset == 1)
    default:
        precondition(saved.issued && saved.appendNotApplied == nil)
        await expectFailure { try await resume(saved) }
        precondition(Fixture.posts == 1 && MusicRebuildJournal.read() == .recoverable(saved))
        Fixture.order.append("22") // A delayed success can only be verified.
        try await resume(saved)
        precondition(Fixture.posts == 1)
    }
    precondition(MusicRebuildJournal.read() == .none)
}
'''


class MusicRebuildAndImportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.binary = Path(tmp.name) / "music"
        main = cls.binary.with_suffix(".swift")
        main.write_text(fixture, encoding="utf-8")
        subprocess.run(["swiftc", str(main), "-o", str(cls.binary)], check=True, timeout=100)

    def exercise(self, *scenarios):
        for scenario in scenarios:
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as tmp:
                subprocess.run([str(self.binary), scenario], cwd=tmp, check=True, timeout=15)

    def test_definite_failure_requires_verified_original_order_before_retry(self):
        self.exercise("cancelBefore", "400", "401", "403", "404", "unverified")

    def test_unknown_outcome_never_reposts(self):
        self.exercise("timeout", "disconnect", "500", "503", "408", "decode", "cancelInFlight")

    def test_only_confirmed_corruption_allows_discard(self):
        self.exercise("storage")
        damaged = section(review, "if recovery == .corrupted", "else if recovery == .temporarilyUnavailable")
        self.assertIn("recoveryChoice = .discard", damaged)
        unavailable = section(review, "if recovery == .temporarilyUnavailable", "else if let plan")
        self.assertNotIn(".discard", unavailable)
        self.assertIn('Button(AppLocalized("Discard record"), role: .destructive) { recover(choice) }', review)

    def test_changed_pending_identities_require_new_confirmation(self):
        self.assertIn('AppLocalized("Add %ld to library"), additions.count', view)
        self.assertIn("model.submit(confirmed: additions)", view)
        self.exercise("expanded", "swapped", "shrunk")

    def test_previous_additions_do_not_override_fresh_library(self):
        self.exercise("partial", "edit")

    def test_202_with_silently_ignored_id_requires_review_and_only_retries_missing_song(self):
        self.exercise("ignored202")

    def test_auth_throttle_and_uncertain_batch_never_fan_out(self):
        self.exercise("batch401", "batch403", "batch429", "batch500")


if __name__ == "__main__":
    unittest.main()
