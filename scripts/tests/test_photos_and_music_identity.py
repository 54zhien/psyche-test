"""Run the Swift review and readback logic against in-memory Photos and Music doubles."""
from pathlib import Path
import subprocess
import tempfile
import unittest


CHAT = Path(__file__).resolve().parents[2] / "src/ios/Views/Chat"


def source(path):
    return (CHAT / path).read_text(encoding="utf-8")


def section(text, start, end):
    offset = text.index(start)
    return text[offset:text.index(end, offset)]


photos = source("PhotoLibraryReviewView.swift")
scanner = source("PhotoLibraryScanner.swift")
service = source("Music/MusicLibraryService.swift")
imports = source("MusicLibraryImport.swift")
local = source("Music/LocalMusicLibrary.swift")
review = source("Music/LocalMusicReviewView.swift")

# Keep the model's scan, deletion, album submission and the scanner's asset recheck.
fixture = r'''
import Foundation
func AppLocalized(_ key: String) -> String { key }
final class LibraryReviewTicket {
    var cancelled = false, committing = false
    func record(_ message: String) {}
}
let PHPhotosErrorDomain = "Photos"
enum PHPhotosError: Int { case userCancelled }
enum PHPhotoLibrary {
    enum Access { case readWrite, authorized, limited }
    static func authorizationStatus(for access: Access) -> Access { .authorized }
    static func requestAuthorization(for access: Access) async -> Access { .authorized }
}
struct PHAsset {
    let localIdentifier: String
    static var available = Set<String>()
    static func fetchAssets(withLocalIdentifiers ids: [String], options: Int?) -> [PHAsset] {
        ids.reversed().filter(available.contains).map(PHAsset.init)
    }
}
extension Array where Element == PHAsset {
    func enumerateObjects(_ body: (PHAsset, Int, Bool) -> Void) {
        for (index, asset) in enumerated() { body(asset, index, false) }
    }
}
struct LibraryPhoto {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
    func matches(_ other: PHAsset) -> Bool { id == other.localIdentifier }
}
struct LibraryPhotoGroup {
    let photos: [LibraryPhoto], identical: Bool
    var keeperID: String, selected = Set<String>()
    var removable: Set<String> { Set(photos.map(\.id)).subtracting([keeperID]) }
    init(assets: [PHAsset], identical: Bool) {
        self.identical = identical
        photos = assets.map(LibraryPhoto.init)
        keeperID = photos[0].id
    }
    mutating func keep(_ id: String) { keeperID = id }
}
''' + section(scanner, "struct LibraryPhotoScan", "/// Bridge PhotoKit") + r'''
enum PhotoLibraryScanner {
    struct Album { let id: String }
    struct Progress {}
    enum ChangeError: Error { case stale }
    static var input = [["A", "B"], ["C", "D"]]
    static var saved = [String]()
    static func albums() async -> [Album] { [] }
    static func scan(days: Int, album: Album?, network: Bool, progress: (Progress) -> Void) async throws -> LibraryPhotoScan {
        PHAsset.available = Set(input.joined())
        return LibraryPhotoScan(groups: input.map { LibraryPhotoGroup(assets: $0.map(PHAsset.init), identical: true) })
    }
''' + section(scanner, "    struct Selection {", "    static func delete(") + r'''
    static func delete(_ selection: Selection) async throws {
        PHAsset.available.subtract(selection.removals.map(\.id))
    }
    static func saveKeepers(_ keepers: [LibraryPhoto], album: String) async throws {
        saved = try validated(keepers).map(\.localIdentifier)
    }
''' + scanner[scanner.index("    private static func validated("):] + (
    section(photos, "@MainActor", "struct PhotoLibraryReviewView:")
    .replace(": ObservableObject", "").replace("@Published ", "")) + r'''

@MainActor func checkPhotos(_ scenario: String) async {
    let model = PhotoReviewModel(ticket: LibraryReviewTicket(), days: 7)
    func remove(_ id: String) async {
        let i = model.groups.firstIndex { $0.removable.contains(id) }!
        model.groups[i].selected = [id]
        let visible = [model.groups[i]]
        model.remove(.init(groups: visible), visible: visible)
        while model.ticket.committing { await Task.yield() }
    }
    model.scan()
    while model.scanning { await Task.yield() }
    let reverse = scenario == "reverse"
    await remove(reverse ? "D" : "B")
    precondition(model.groups.count == 1 && model.canSaveKeepers)
    precondition(model.keepers.map(\.id) == ["A", "C"])
    if reverse { model.groups[0].keep("B") }
    if scenario != "partial" { await remove(reverse ? "A" : "D") }
    precondition(model.groups.isEmpty == (scenario != "partial") && model.canSaveKeepers)
    if scenario == "stale" { PHAsset.available.remove("A") }
    model.albumName = "Keepers"
    model.makeAlbum()
    while model.ticket.committing { await Task.yield() }
    if scenario == "stale" {
        precondition(!model.albumSaved && PhotoLibraryScanner.saved.isEmpty)
    } else {
        precondition(model.albumSaved && PhotoLibraryScanner.saved == [reverse ? "B" : "A", "C"])
    }
    PhotoLibraryScanner.input = []
    model.scan()
    while model.scanning { await Task.yield() }
    precondition(!model.canSaveKeepers && model.keepers.isEmpty)
}

typealias MusicItemID = String
extension String { var rawValue: String { self } }
struct Parameters: Encodable {
    var id: String?, catalogId: String?, isLibrary: Bool?
}
struct Song {
    let id: MusicItemID
    var albumTitle: String? = "Original", title = "Song", artistName = "Artist"
    var duration: Double? = 180, isrc: String? = "SAME"
    var trackNumber: Int? = 3, discNumber: Int? = 1
    var playParameters: Parameters?
}
struct Playlist {
    let name = "List", standardDescription: String? = nil
    struct Entry {
        enum Item { case song(Song), musicVideo(Song) }
        let id = UUID()
        let item: Item?
    }
}
enum MusicLibraryService {
    static var reads = [[Song]](), count = 0
    static func snapshot(_ id: MusicItemID) async throws -> MusicPlaylistSnapshot {
        count += 1
        let songs = reads.count > 1 ? reads.removeFirst() : reads[0]
        return MusicPlaylistSnapshot(playlist: Playlist(), entries: songs.map { .init(item: .song($0)) })
    }
}
enum MusicImportSource {
''' + section(imports, "    static func normalized(", "    static func lines(") + r'''
}
enum MusicImportIndex {
''' + section(imports, "    static func recording(", "    static func read()") + r'''
}
''' + section(service, "struct MusicSongIdentity", "    func validate()").replace(
    "Task.sleep(for: .milliseconds(delay))", "Task.sleep(nanoseconds: UInt64(delay))") + r'''
}
let a = Song(id: "101"), b = Song(id: "202", albumTitle: "Compilation")
func checkOrder(_ expected: [Song], reads: [[Song]], appended: [Song] = [], matches: Bool) async {
    MusicLibraryService.reads = reads
    MusicLibraryService.count = 0
    let entries = expected.map { Playlist.Entry(item: .song($0)) }
    let result = await MusicPlaylistSnapshot.matchesSaved(id: "list", name: "List", entries: entries, appended: appended)
    precondition(result == matches)
}
func checkVersions() async {
    precondition(MusicImportIndex.sameRecording(a, b))
    await checkOrder([b, a], reads: [[a, b]], matches: false)
    await checkOrder([b, a], reads: [[b, a]], matches: true)
    await checkOrder([b, a], reads: [[a, b], [b, a]], matches: true)
    precondition(MusicLibraryService.count == 2)
    await checkOrder([], reads: [[a, b]], appended: [b, a], matches: false)
    await checkOrder([a], reads: [[Song(id: "303")]], matches: false)
}
func checkMapping() async {
    var library = Song(id: "i.library", duration: 180.7)
    await checkOrder([], reads: [[library]], appended: [a], matches: true)
    await checkOrder([b], reads: [[library]], matches: false)
    library.duration = 200
    await checkOrder([a], reads: [[library]], matches: false)
    library.duration = nil
    await checkOrder([a], reads: [[library]], matches: false)
    library.playParameters = Parameters(catalogId: "101")
    await checkOrder([a], reads: [[library]], matches: true)
    library.duration = 180
    library.playParameters = Parameters(catalogId: "303")
    await checkOrder([a], reads: [[library]], matches: false)
}

struct LocalMusicSong {
    let id: UInt64, storeID: String?
    let title = "Song", artist = "Artist"
    var album = "Original"
}
''' + section(local, "struct LocalMusicCandidate:", "struct LocalMusicSong:") + r'''
struct LocalMusicRow { let id: UInt64 }
struct LocalMusicLibrary {
    static let shared = Self()
    func rows(_ section: Int, query: String, tracks: [LocalMusicSong], playlists: [Int]) async throws -> [LocalMusicRow] {
        tracks.map { LocalMusicRow(id: $0.id) }
    }
}
final class Review {
    let candidates: Set<LocalMusicCandidate>?, tracks: [LocalMusicSong]
    var requestedCount: Int? = 1, selection = Set<UInt64>()
    var rows = [LocalMusicRow](), query = "", visibleQuery: String?, didResolveInitialSelection = false
    let section = 0, playlists = [Int](), isAlbum = false, isPlaylist = false
    var state: (message: String?, busy: Bool) = (nil, false)
    init(_ song: Song, _ items: [LocalMusicSong]) {
        candidates = [LocalMusicCandidate(song)]
        var tracks = items
''' + section(local, "        if let candidates {", "        guard Set(tracks.map") + r'''
        self.tracks = tracks
    }
''' + section(review, "    private func verifiedSong(", "    private func toggle(").replace(
    "private func search()", "func search()") + r'''
}
func checkSelection() async {
    let deviceA = LocalMusicSong(id: 1, storeID: "101"), deviceB = LocalMusicSong(id: 2, storeID: "202")
    let library = Song(id: "i.A", playParameters: Parameters(id: "i.A", catalogId: "101", isLibrary: true))
    for song in [a, library] {
        let match = Review(song, [deviceA, .init(id: 3, storeID: "303", album: "Other")])
        await match.search()
        precondition(match.selection == [1])
        match.selection.removeAll()
        await match.search()
        precondition(match.selection.isEmpty)
    }
    for review in [Review(a, [deviceB]), Review(Song(id: "i.missing"), [deviceA]),
                   Review(a, [.init(id: 1, storeID: nil)]), Review(Song(id: "0"), [.init(id: 1, storeID: nil)])] {
        await review.search()
        precondition(review.rows.count == 1 && review.selection.isEmpty)
    }
    let multiple = Review(a, [deviceA, deviceB])
    await multiple.search()
    precondition(multiple.rows.count == 2 && multiple.selection.isEmpty)
    let collapsed = Review(a, [deviceA])
    collapsed.requestedCount = 2
    await collapsed.search()
    precondition(collapsed.selection.isEmpty)
}
switch CommandLine.arguments[1] {
case "versions": await checkVersions()
case "mapping": await checkMapping()
case "strongID":
    let localized = Song(id: "i.A", albumTitle: "Localized title", playParameters: Parameters(catalogId: "101"))
    await checkOrder([a], reads: [[localized]], matches: true)
    let conflict = Song(id: "i.A", playParameters: Parameters(catalogId: "202"))
    await checkOrder([localized], reads: [[conflict]], matches: false)
    let alias = Song(id: "i.alias", playParameters: Parameters(id: "i.A"))
    await checkOrder([localized], reads: [[alias]], matches: true)
case "positions":
    let second = Song(id: "202", discNumber: 2)
    let firstRead = Song(id: "i.A"), secondRead = Song(id: "i.B", discNumber: 2)
    await checkOrder([second, a], reads: [[firstRead, secondRead]], matches: false)
    await checkOrder([second, a], reads: [[secondRead, firstRead]], matches: true)
    await checkOrder([], reads: [[Song(id: "i.C", trackNumber: 4)]], appended: [a], matches: false)
    await checkOrder([a], reads: [[Song(id: "i.A", trackNumber: nil, discNumber: nil)]], matches: true)
case "selection": await checkSelection()
case let scenario: await checkPhotos(scenario)
}
'''


class PhotosAndMusicIdentityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.binary = Path(tmp.name) / "identity"
        main = cls.binary.with_suffix(".swift")
        main.write_text(fixture, encoding="utf-8")
        subprocess.run(["swiftc", str(main), "-o", str(cls.binary)], check=True, timeout=100)

    def exercise(self, *scenarios):
        for scenario in scenarios:
            with self.subTest(scenario=scenario):
                subprocess.run([str(self.binary), scenario], cwd=self.binary.parent, check=True, timeout=10)

    def test_album_after_partial_and_complete_cleanup(self):
        self.exercise("partial", "complete", "reverse", "stale")
        self.assertIn("if model.canSaveKeepers {", photos)

    def test_same_isrc_does_not_verify_an_old_order(self):
        self.exercise("versions")

    def test_catalog_to_library_requires_version_evidence(self):
        self.exercise("mapping")

    def test_strong_identity_precedes_album_display_name(self):
        self.exercise("strongID")

    def test_metadata_fallback_distinguishes_disc_and_track_positions(self):
        self.exercise("positions")

    def test_auto_selection_requires_one_verified_store_id(self):
        self.exercise("selection")


if __name__ == "__main__":
    unittest.main()
