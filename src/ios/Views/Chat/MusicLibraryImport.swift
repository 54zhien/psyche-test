import Foundation
import MusicKit
import Vision
import ImageIO

enum MusicImportDestination: String, CaseIterable {
    case library, playlist, both

    var title: String {
        switch self {
        case .library: return AppLocalized("Library only")
        case .playlist: return AppLocalized("Playlist only")
        case .both: return AppLocalized("Both")
        }
    }
}

struct MusicImportLine: Identifiable, Sendable {
    let id = UUID()
    let input: String
    var options: [Song]
    var index = 0
    var selected: Bool
    var note: String?

    var song: Song? { options.indices.contains(index) ? options[index] : nil }
    var isAvailable: Bool { song?.playParameters != nil }
}

struct MusicImportIndex: Sendable {
    private var ids = Set<MusicItemID>()
    private var products = Set<String>()
    private var recordings = Set<String>()
    private var metadata = Set<String>()
    private var untagged = Set<String>()

    func contains(_ song: Song) -> Bool {
        if containsVersion(song) { return true }
        if let code = Self.recording(song) {
            if recordings.contains(code) { return true }
            return Self.metadataKey(song).map(untagged.contains) ?? false
        }
        return Self.metadataKey(song).map(metadata.contains) ?? false
    }

    func containsVersion(_ song: Song) -> Bool {
        ids.contains(song.id) || MusicSongIdentity(song).storeID.map(products.contains) == true
    }

    mutating func insert(_ song: Song) {
        ids.insert(song.id)
        if let id = MusicSongIdentity(song).storeID { products.insert(id) }
        let code = Self.recording(song)
        if let code { recordings.insert(code) }
        if let key = Self.metadataKey(song) {
            metadata.insert(key)
            if code == nil { untagged.insert(key) }
        }
    }

    static func recording(_ song: Song) -> String? {
        guard let value = song.isrc?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value.uppercased()
    }

    static func sameRecording(_ first: Song, _ second: Song) -> Bool {
        if let a = recording(first), let b = recording(second) { return a == b }
        if first.id == second.id { return true }
        guard let key = metadataKey(first) else { return false }
        return key == metadataKey(second)
    }

    // Metadata is a fallback only when an ISRC is missing on either side.
    private static func metadataKey(_ song: Song) -> String? {
        guard let album = song.albumTitle, !album.isEmpty, let duration = song.duration,
              let seconds = Int(exactly: duration.rounded()), seconds > 0 else { return nil }
        let fields = [song.title, song.artistName, album].map(MusicImportSource.normalized)
        guard !fields.contains("") else { return nil }
        return fields.joined(separator: "\u{1f}") + "|\(seconds)"
    }

    static func read() async throws -> Self {
        var index = Self()
        for song in try await MusicLibraryService.all(Song.self) { index.insert(song) }
        return index
    }
}

enum MusicImportSource {
    enum Issue: LocalizedError {
        case empty, noAccount, syncOff, access, badURL, unreadable, tooLarge, emptyImage, noTracks
        var errorDescription: String? {
            switch self {
            case .empty: return AppLocalized("Enter at least one song or an Apple Music link.")
            case .noAccount: return AppLocalized("Sign in to an active Apple Music subscription to import songs.")
            case .syncOff: return AppLocalized("Turn on Sync Library in Music settings, then try again.")
            case .access: return AppLocalized("Allow media and Apple Music access for Psyche, then try again.")
            case .badURL: return AppLocalized("Use an Apple Music song, album or public playlist link.")
            case .unreadable: return AppLocalized("Choose a readable text file or a playlist screenshot.")
            case .tooLarge: return AppLocalized("Split this list into smaller parts before importing.")
            case .emptyImage: return AppLocalized("No text found. Try a clearer screenshot or paste the list.")
            case .noTracks: return AppLocalized("No songs were available for this link in your region.")
            }
        }
    }

    static func authorize() async throws {
        try await MusicLibraryService.requestAccess()
        let subscription = try await MusicSubscription.current
        guard subscription.canPlayCatalogContent else { throw Issue.noAccount }
        guard subscription.hasCloudLibraryEnabled else { throw Issue.syncOff }
    }

    static func normalized(_ input: String) -> String {
        input.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    static func lines(_ text: String) throws -> [String] {
        guard text.utf8.count <= 262_144 else { throw Issue.tooLarge }
        var seen = Set<String>()
        let lines = text.split(whereSeparator: \.isNewline).compactMap { part -> String? in
            let line = String(part)
                .replacingOccurrences(of: #"^\s*(?:[•·*]\s*|[-–]\s+|\d{1,4}\s*[.)、]\s+)"#,
                                      with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), seen.insert(line).inserted else { return nil }
            return line
        }
        guard !lines.isEmpty else { throw Issue.empty }
        guard lines.allSatisfy({ $0.count <= 2048 }) else { throw Issue.tooLarge }
        return lines
    }

    static func httpStatus(_ error: Error) -> Int? {
        (error as? MusicDataRequest.Error)?.status ?? (error as? MusicCloudLibrary.ResponseError)?.status
    }

    static func stopBatch(_ error: Error) -> Bool {
        guard let status = httpStatus(error) else { return false }
        return [401, 403, 429].contains(status)
    }

    static func retryLimited<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do { return try await operation() }
            catch {
                guard httpStatus(error) == 429, attempt < 2 else { throw error }
                try await Task.sleep(for: .milliseconds((1_000 << attempt) + Int.random(in: 0...300)))
                attempt += 1
            }
        }
    }

    private static func songID(_ line: String) -> String? {
        guard let url = URLComponents(string: line), url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "music.apple.com" else { return nil }
        let parts = url.path.split(separator: "/")
        let id = url.queryItems?.first { $0.name == "i" }?.value ?? (parts.contains("song") ? parts.last.map(String.init) : nil)
        guard let id, let number = UInt64(id), number > 0, String(number) == id else { return nil }
        return id
    }

    // One bounded pool for searches, album/playlist links and batches of song
    // links. Fill slots by input line, never by completion order.
    static func resolveBatch(_ lines: [String], candidates: Int = 8,
                             progress: @escaping @MainActor (Double) throws -> Void = { _ in }) async throws -> [MusicImportLine] {
        var jobs = [[Int]]()
        var links = [Int]()
        for index in lines.indices {
            if songID(lines[index]) != nil { links.append(index) }
            else { jobs.append([index]) }
        }
        for start in stride(from: 0, to: links.count, by: 100) {
            jobs.append(Array(links.dropFirst(start).prefix(100)))
        }
        typealias Rows = [(Int, [MusicImportLine])]
        return try await withThrowingTaskGroup(of: Rows.self) { group in
            var slots = Array(repeating: [MusicImportLine](), count: lines.count)
            var completed = 0
            func enqueue(_ job: [Int]) {
                group.addTask {
                    do {
                        let ids = job.compactMap { songID(lines[$0]) }
                        if !ids.isEmpty {
                            let items = try await MusicCloudLibrary.catalogItems(Array(Set(ids)), kind: .songs)
                            let songs = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, Song)? in
                                guard case .song(let song) = item else { return nil }
                                return (song.id.rawValue, song)
                            })
                            return zip(job, ids).map { index, id in
                                let row = songs[id].map(exact) ?? MusicImportLine(input: lines[index], options: [],
                                    selected: false, note: AppLocalized("No match"))
                                return (index, [row])
                            }
                        }
                        let index = job[0]
                        let rows = try await retryLimited { try await resolve(lines[index], candidates: candidates) }
                        return [(index, rows)]
                    } catch {
                        try Task.checkCancellation()
                        if stopBatch(error) { throw error }
                        return job.map { ($0, [MusicImportLine(input: lines[$0], options: [], selected: false,
                                                              note: error.localizedDescription)]) }
                    }
                }
            }
            var pending = jobs.makeIterator()
            for _ in 0..<6 { if let job = pending.next() { enqueue(job) } }
            while let rows = try await group.next() {
                for (index, entries) in rows { slots[index] = entries }
                completed += rows.count
                try await progress(Double(completed) / Double(lines.count))
                if let job = pending.next() { enqueue(job) }
            }
            return slots.flatMap { $0 }
        }
    }

    static func resolve(_ input: String, candidates: Int = 8) async throws -> [MusicImportLine] {
        if let url = URLComponents(string: input), url.scheme != nil, url.host != nil {
            guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "music.apple.com" else {
                throw Issue.badURL
            }
            let path = url.path.split(separator: "/").map(String.init)
            guard let last = path.last else { throw Issue.badURL }
            let trackID = url.queryItems?.first(where: { $0.name == "i" })?.value
            if trackID == nil, path.contains("playlist"), last.hasPrefix("pl.") {
                let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(last))
                let items = try await request.response().items
                guard items.count == 1, let item = items.first, item.id.rawValue == last else { throw Issue.noTracks }
                return try await tracks(item.with([.tracks]).tracks)
            }
            if trackID == nil, path.contains("album"), last.allSatisfy(\.isNumber) {
                let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(last))
                let items = try await request.response().items
                guard items.count == 1, let item = items.first, item.id.rawValue == last else { throw Issue.noTracks }
                return try await tracks(item.with([.tracks]).tracks)
            }
            guard let id = songID(input) else { throw Issue.badURL }
            let items = try await MusicCloudLibrary.catalogItems([id], kind: .songs)
            guard case .song(let song) = items.first else { throw Issue.noTracks }
            return [exact(song)]
        }

        let cleaned = input.replacingOccurrences(of: #"[《》“”"]"#, with: "", options: .regularExpression)
        let pieces = cleaned.replacingOccurrences(of: #"\s+[-–—]\s+|\t+|[，,]\s*"#, with: "\t",
                                                 options: .regularExpression)
            .split(separator: "\t").map { String($0).trimmingCharacters(in: .whitespaces) }
        let term = pieces.joined(separator: " ")
        guard !term.isEmpty else { throw Issue.empty }
        var search = MusicCatalogSearchRequest(term: term, types: [Song.self])
        search.limit = min(10, max(5, candidates))
        let candidates = Array(try await search.response().songs)
        let parts = pieces.map(normalized)
        // Accept either common artist/title order. A bare title, live edit or
        // cover with more than one recording is left for the user to resolve.
        func score(_ song: Song) -> Int {
            let title = normalized(song.title), artist = normalized(song.artistName)
            if parts.count == 2 && ((parts[0] == title && parts[1] == artist)
                || (parts[1] == title && parts[0] == artist)) { return 3 }
            if normalized(term) == title { return 2 }
            if parts.contains(title) { return 1 }
            return 0
        }
        let ranked = candidates.enumerated().sorted { lhs, rhs in
            let a = score(lhs.element), b = score(rhs.element)
            return a == b ? lhs.offset < rhs.offset : a > b
        }.map(\.element)
        guard let best = ranked.first else {
            return [MusicImportLine(input: input, options: [], selected: false, note: AppLocalized("No match"))]
        }
        let top = score(best)
        let recordings = Set(ranked.filter { score($0) == top }.map { MusicImportIndex.recording($0) ?? $0.id.rawValue })
        let confident = top >= 2 && recordings.count == 1 && best.playParameters != nil
        return [MusicImportLine(input: input, options: ranked, selected: confident,
                                note: confident ? nil : AppLocalized("Check the version"))]
    }

    private static func exact(_ song: Song) -> MusicImportLine {
        MusicImportLine(input: song.title, options: [song], selected: song.playParameters != nil)
    }

    private static func tracks(_ source: MusicItemCollection<Track>?) async throws -> [MusicImportLine] {
        var entries = [MusicImportLine]()
        for track in try await MusicLibraryService.batches(source) {
            if case let .song(song) = track { entries.append(exact(song)) }
        }
        guard !entries.isEmpty else { throw Issue.noTracks }
        return entries
    }

    static func readTextFile(_ url: URL) async throws -> String {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 262_145), !data.isEmpty else { throw Issue.unreadable }
        guard data.count <= 262_144 else { throw Issue.tooLarge }
        let encoding: String.Encoding = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding) else { throw Issue.unreadable }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
    }

    /// Vision runs on the device. The editable result is never sent back
    /// to the chat and only the confirmed query lines are sent to MusicKit.
    static func recognize(_ data: Data) async throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3600
              ] as CFDictionary) else { throw Issue.unreadable }
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: thumb).perform([request])
        let observations = (request.results ?? []).compactMap { item -> (CGRect, String)? in
            guard let text = item.topCandidates(1).first?.string,
                  text.range(of: #"^\s*(?:(?:\d+:)?\d+:\d\d|\d+[%％]?)\s*$"#, options: .regularExpression) == nil else { return nil }
            return (item.boundingBox, text)
        }.sorted { $0.0.midY > $1.0.midY }
        guard !observations.isEmpty else { throw Issue.emptyImage }
        var rows: [[(CGRect, String)]] = []
        for observation in observations {
            if let previous = rows.last?.first?.0,
               abs(previous.midY - observation.0.midY) < min(previous.height, observation.0.height) * 0.48 {
                rows[rows.count - 1].append(observation)
            } else {
                rows.append([observation])
            }
        }
        return rows.map { row in row.sorted { $0.0.minX < $1.0.minX }.map(\.1).joined(separator: " - ") }
            .joined(separator: "\n")
    }
}
