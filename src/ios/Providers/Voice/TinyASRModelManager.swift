import Foundation
#if canImport(zlib)
import zlib
#endif
#if os(iOS)
import Combine
#endif

struct TinyASRModelPack: Identifiable, Sendable {
    let id: String
    let languageCodes: [String]
    let approxDownloadMB: Int

    var remoteFileName: String { "\(id).tzf.gz" }
    var displayName: String {
        languageCodes.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
            .joined(separator: " · ")
    }

    static let revision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
    var downloadURL: URL {
        URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(Self.revision)/models/\(remoteFileName)")!
    }

    // Catalog order breaks ties between installed packs and sets the download default.
    static let all: [Self] = [
        .init(id: "zh", languageCodes: ["zh"], approxDownloadMB: 37),
        .init(id: "en-es-it-pt", languageCodes: ["en", "es", "it", "pt"], approxDownloadMB: 32),
        .init(id: "ja", languageCodes: ["ja"], approxDownloadMB: 39),
        .init(id: "ko", languageCodes: ["ko"], approxDownloadMB: 38),
        .init(id: "fr-de", languageCodes: ["fr", "de"], approxDownloadMB: 32),
        .init(id: "en-ru-uk", languageCodes: ["ru", "uk", "en"], approxDownloadMB: 33),
        .init(id: "yue", languageCodes: ["yue"], approxDownloadMB: 40)
    ]

    static func match(_ language: String?, installed: (String) -> Bool = { _ in false }) -> (pack: Self, lang: String)? {
        guard let language else { return nil }
        let parts = language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard var base = parts.first.map(String.init) else { return nil }
        if base == "zh", parts.contains("hk") || parts.contains("yue") { base = "yue" }
        let candidates = all.filter { $0.languageCodes.contains(base) }
        guard let pack = candidates.first(where: { installed($0.id) }) ?? candidates.first else { return nil }
        if base == "zh" {
            let traditional = parts.contains("hant") || parts.contains("tw") || parts.contains("mo")
            return (pack, traditional ? "zh-Hant" : "zh-Hans")
        }
        return (pack, base)
    }
}

struct TinyASRAutomaticDownloads {
    private var suppressed: Set<String> = []
    private var retryAfter: [String: Date] = [:]

    func allows(_ id: String, now: Date = Date()) -> Bool {
        !suppressed.contains(id) && now >= (retryAfter[id] ?? .distantPast)
    }

    mutating func suppress(_ id: String) { suppressed.insert(id) }
    mutating func failed(_ id: String, now: Date = Date()) {
        retryAfter[id] = now.addingTimeInterval(60)
    }
}

/// Only recognizer format errors invalidate an installation. The pinned Rust
/// API reports VAD, ONNX, file access and caller errors separately.
struct TinyASRInvalidModel: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }

    static func isModelError(_ message: String) -> Bool {
        message.hasPrefix("not a tinyasr model file") ||
        message.hasPrefix("this model does not have the language given:") ||
        (message.hasPrefix("model file: ") && !message.hasPrefix("model file: cannot "))
    }
}

struct TinyASRModelFile: Sendable {
    // A late failure from a deleted model must not remove its replacement.
    let installationID = UUID()
    let url: URL
    let bytes: Int64

    static func validateHeader(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 4), header.count == 4,
              header.starts(with: "TZF".utf8), (0x31...0x37).contains(header[3]) else {
            throw TinyASRInvalidModel(reason: "Invalid TinyASR model (expected TZF1–TZF7)")
        }
    }
}

struct TinyASRAssets: Sendable {
    let model: TinyASRModelFile
    let vad: URL
    let paragraphs: URL?
    let lang: String

    // TinyPar is optional. Speech authorization and transcription use the same readiness test.
    static func resolve(language: String?, vad: URL?, paragraphs: URL?,
                        installedModel: (String) -> TinyASRModelFile?) -> Self? {
        guard let vad, let match = TinyASRModelPack.match(language, installed: { installedModel($0) != nil }),
              let model = installedModel(match.pack.id) else { return nil }
        return Self(model: model, vad: vad, paragraphs: paragraphs, lang: match.lang)
    }
}

enum TinyASRGzip {
    // gzread validates the CRC, but also accepts plain files in transparent mode.
    static func decompress(_ source: URL, to output: URL,
                           cancelled: () -> Bool = { false }) throws {
        let header = try FileHandle(forReadingFrom: source)
        defer { try? header.close() }
        guard try header.read(upToCount: 2) == Data([0x1f, 0x8b]),
              let input = gzopen(source.path, "rb") else { throw CocoaError(.fileReadCorruptFile) }
        defer { gzclose(input) }
        try Data().write(to: output, options: .withoutOverwriting)
        let destination = try FileHandle(forWritingTo: output)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var total = 0
        while true {
            if cancelled() { throw CancellationError() }
            let count = buffer.withUnsafeMutableBytes { gzread(input, $0.baseAddress, UInt32($0.count)) }
            if count == 0 {
                var status: Int32 = 0
                gzerror(input, &status)
                guard status == Z_OK, gzeof(input) != 0 else { throw CocoaError(.fileReadCorruptFile) }
                break
            }
            total += Int(count)
            guard count > 0, total <= 128 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
            try destination.write(contentsOf: buffer.prefix(Int(count)))
        }
        try destination.close()
    }
}

#if os(iOS)
@MainActor
final class TinyASRModelManager: ObservableObject {
    static let shared = TinyASRModelManager()
    let vad = Bundle.main.url(forResource: "silero_vad", withExtension: "onnx")
    let paragraphs = Bundle.main.url(forResource: "tinypar", withExtension: "tpar")
    private let directory = URL.applicationSupportDirectory
        .appending(path: "Psyche/TinyASR/models", directoryHint: .isDirectory)
    @Published private(set) var installed: [String: TinyASRModelFile] = [:]
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var errors: [String: String] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var automatic = TinyASRAutomaticDownloads()

    var usedBytes: Int64 { installed.values.reduce(0) { $0 + $1.bytes } }

    private init() {
        for pack in TinyASRModelPack.all {
            let url = file(pack.id)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try TinyASRModelFile.validateHeader(url)
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                installed[pack.id] = TinyASRModelFile(url: url, bytes: Int64(size))
            } catch let error as TinyASRInvalidModel {
                try? FileManager.default.removeItem(at: url)
                errors[pack.id] = error.localizedDescription
            } catch {
                errors[pack.id] = error.localizedDescription
            }
        }
        // A process killed during inflation may have left a private staging file.
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "partial" { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func file(_ id: String) -> URL { directory.appendingPathComponent("\(id).tzf") }

    private func installedModel(_ id: String) -> TinyASRModelFile? {
        guard let model = installed[id], tasks[id] == nil,
              FileManager.default.isReadableFile(atPath: model.url.path) else { return nil }
        return model
    }

    func assets(forLanguage language: String?) -> TinyASRAssets? {
        TinyASRAssets.resolve(language: language, vad: vad, paragraphs: paragraphs, installedModel: installedModel)
    }

    func triggerFirstUseDownloadIfNeeded(forLanguage language: String?) {
        guard let pack = TinyASRModelPack.match(language, installed: { installedModel($0) != nil })?.pack,
              automatic.allows(pack.id) else { return }
        download(pack)
    }

    func download(_ pack: TinyASRModelPack) {
        let id = pack.id
        guard tasks[id] == nil, installed[id] == nil else { return }
        errors[id] = nil
        let delegate = TinyASRDownload(pack: pack, directory: directory)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: pack.downloadURL)
        tasks[id] = task
        progress[id] = 0
        task.resume()
        session.finishTasksAndInvalidate()
    }

    func cancel(_ pack: TinyASRModelPack) {
        automatic.suppress(pack.id)
        tasks.removeValue(forKey: pack.id)?.cancel()
        progress[pack.id] = nil
    }

    func delete(_ pack: TinyASRModelPack) {
        guard let model = installed[pack.id] else { return }
        do {
            try FileManager.default.removeItem(at: model.url)
            automatic.suppress(pack.id)
            installed[pack.id] = nil
            errors[pack.id] = nil
            Task { await TinyASRBridge.shared.unload(model: model) }
        } catch {
            errors[pack.id] = error.localizedDescription
        }
    }

    func invalidate(_ model: TinyASRModelFile, error: TinyASRInvalidModel) {
        let id = model.url.deletingPathExtension().lastPathComponent
        guard installed[id]?.installationID == model.installationID else { return }
        installed[id] = nil
        errors[id] = error.localizedDescription
        automatic.failed(id)
        do {
            try FileManager.default.removeItem(at: model.url)
        } catch {
            VoiceLog.log("TinyASR could not remove invalid \(id): \(error.localizedDescription)")
        }
        Task { await TinyASRBridge.shared.unload(model: model) }
    }

    fileprivate func report(_ value: Double, id: String, task: URLSessionDownloadTask) {
        // Publish at most one update per percentage point, even on fast Wi-Fi.
        guard tasks[id] === task, Int(value * 100) > Int((progress[id] ?? 0) * 100) else { return }
        progress[id] = value
    }

    fileprivate func finish(_ result: Result<URL, Error>, pack: TinyASRModelPack, task: URLSessionDownloadTask) async {
        let id = pack.id
        // Canceled or replaced downloads can still deliver late delegate callbacks.
        defer { if case .success(let temp) = result { try? FileManager.default.removeItem(at: temp) } }
        guard tasks[id] === task else { return }
        defer {
            if tasks[id] === task {
                tasks[id] = nil
                progress[id] = nil
            }
        }
        do {
            let temp = try result.get()
            if let vad {
                try await TinyASRBridge.shared.validate(model: temp, vad: vad, pack: pack)
            }
            guard tasks[id] === task else { return }
            let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            // The staging file already excludes backups. A same-directory rename
            // publishes it atomically, without exposing partial data to the decoder.
            guard rename(temp.path, file(id).path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            installed[id] = TinyASRModelFile(url: file(id), bytes: Int64(size))
        } catch {
            guard tasks[id] === task else { return }
            automatic.failed(id)
            errors[id] = error.localizedDescription
            VoiceLog.log("TinyASR download \(id) failed: \(error.localizedDescription)")
        }
    }
}

private final class TinyASRDownload: NSObject, URLSessionDownloadDelegate {
    let pack: TinyASRModelPack
    let directory: URL

    init(pack: TinyASRModelPack, directory: URL) {
        self.pack = pack
        self.directory = directory
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : Int64(pack.approxDownloadMB * 1_000_000)
        let fraction = min(Double(totalBytesWritten) / Double(total), 1)
        Task { @MainActor in TinyASRModelManager.shared.report(fraction, id: pack.id, task: downloadTask) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession owns location only until this off-main delegate call returns.
        let result = Result<URL, Error> {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            var temp = directory.appendingPathComponent("\(UUID().uuidString).partial")
            do {
                try TinyASRGzip.decompress(location, to: temp) { downloadTask.state == .canceling }
                try TinyASRModelFile.validateHeader(temp)
                try temp.setResourceValues(values)
                return temp
            } catch {
                try? FileManager.default.removeItem(at: temp)
                throw error
            }
        }
        Task { await TinyASRModelManager.shared.finish(result, pack: pack, task: downloadTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let task = task as? URLSessionDownloadTask else { return }
        Task { await TinyASRModelManager.shared.finish(.failure(error), pack: pack, task: task) }
    }
}
#endif
