import Foundation
import MusicKit
import Vision
import ImageIO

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
    private var keys = Set<String>()

    func contains(_ song: Song) -> Bool {
        !keys.isDisjoint(with: Self.identifiers(song))
    }

    mutating func insert(_ song: Song) {
        keys.formUnion(Self.identifiers(song))
    }

    // A library ID may differ from a catalog ID. Preserve versions when
    // matching local imports that have neither a catalog ID nor an ISRC.
    private static func identifiers(_ song: Song) -> [String] {
        var values = ["id:" + song.id.rawValue]
        if let isrc = song.isrc, !isrc.isEmpty { values.append("isrc:" + isrc.uppercased()) }
        if let album = song.albumTitle, !album.isEmpty, let duration = song.duration {
            let metadata = [song.title, song.artistName, album].map(MusicImportSource.normalized).joined(separator: "|")
            values.append("metadata:\(metadata)|\(Int(duration.rounded()))")
        }
        return values
    }

    static func read() async throws -> Self {
        var index = Self()
        var request = MusicLibraryRequest<Song>()
        request.limit = 300
        var firstID: MusicItemID?
        while true {
            try Task.checkCancellation()
            let songs = try await request.response().items
            guard let first = songs.first, first.id != firstID else { break }
            firstID = first.id
            for song in songs { index.insert(song) }
            request.offset += songs.count
            if !songs.hasNextBatch && songs.count < request.limit { break }
        }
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
            case .badURL: return AppLocalized("Use an Apple Music song or public playlist link.")
            case .unreadable: return AppLocalized("Choose a readable text file or a playlist screenshot.")
            case .tooLarge: return AppLocalized("Split this list into smaller parts before importing.")
            case .emptyImage: return AppLocalized("No text found. Try a clearer screenshot or paste the list.")
            case .noTracks: return AppLocalized("No songs were available for this link in your region.")
            }
        }
    }

    static func authorize() async throws {
        let status = await MusicAuthorization.request()
        guard status == .authorized else { throw Issue.access }
        try Task.checkCancellation()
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

    static func resolve(_ input: String) async throws -> [MusicImportLine] {
        if let url = URLComponents(string: input), url.scheme != nil, url.host != nil {
            guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "music.apple.com" else {
                throw Issue.badURL
            }
            let path = url.path.split(separator: "/").map(String.init)
            guard let last = path.last else { throw Issue.badURL }
            if path.contains("playlist"), last.hasPrefix("pl.") {
                return try await playlist(MusicItemID(last))
            }
            let trackID = url.queryItems?.first(where: { $0.name == "i" })?.value
            guard let id = trackID ?? (path.contains("song") ? last : nil),
                  !id.isEmpty, id.allSatisfy(\.isNumber) else { throw Issue.badURL }
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
            guard let song = try await request.response().items.first else { throw Issue.noTracks }
            return [exact(song)]
        }

        let cleaned = input.replacingOccurrences(of: #"[《》“”"]"#, with: "", options: .regularExpression)
        let pieces = cleaned.replacingOccurrences(of: #"\s+[-–—]\s+|\t+|[，,]\s*"#, with: "\t",
                                                 options: .regularExpression)
            .split(separator: "\t").map { String($0).trimmingCharacters(in: .whitespaces) }
        let term = pieces.joined(separator: " ")
        guard !term.isEmpty else { throw Issue.empty }
        var search = MusicCatalogSearchRequest(term: term, types: [Song.self])
        search.limit = 10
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
        let recordings = Set(ranked.filter { score($0) == top }.map { $0.isrc ?? $0.id.rawValue })
        let confident = top >= 2 && recordings.count == 1 && best.playParameters != nil
        return [MusicImportLine(input: input, options: ranked, selected: confident,
                                note: confident ? nil : AppLocalized("Check the version"))]
    }

    private static func exact(_ song: Song) -> MusicImportLine {
        MusicImportLine(input: song.title, options: [song], selected: song.playParameters != nil)
    }

    private static func playlist(_ id: MusicItemID) async throws -> [MusicImportLine] {
        let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: id)
        guard let item = try await request.response().items.first else { throw Issue.noTracks }
        var batch = try await item.with([.tracks]).tracks
        var entries = [MusicImportLine]()
        while let tracks = batch {
            try Task.checkCancellation()
            for track in tracks {
                if case let .song(song) = track { entries.append(exact(song)) }
            }
            guard tracks.hasNextBatch, !tracks.isEmpty else { break }
            batch = try await tracks.nextBatch()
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
