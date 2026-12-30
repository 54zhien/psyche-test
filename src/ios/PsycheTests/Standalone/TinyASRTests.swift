// From the repository root (Linux Swift, zlib1g-dev):
// swiftc -import-objc-header /usr/include/zlib.h -lz src/ios/Providers/Voice/{TinyASRModelManager,TinyASRBridge}.swift src/ios/PsycheTests/Standalone/TinyASRTests.swift -o /tmp/tinyasr-tests && /tmp/tinyasr-tests
// On macOS omit -import-objc-header /usr/include/zlib.h.
import Foundation
#if canImport(zlib)
import zlib
#endif

@main
enum TinyASRTests {
    static func main() throws {
        try testVoiceSegments()
        for (locale, id, lang) in [
            ("zh-CN", "zh", "zh-Hans"), ("zh-Hans", "zh", "zh-Hans"),
            ("zh-TW", "zh", "zh-Hant"), ("zh_Hant_TW", "zh", "zh-Hant"),
            ("zh-Hant-HK", "yue", "yue"), ("zh-HK", "yue", "yue"), ("yue", "yue", "yue"),
            ("en-US", "en-es-it-pt", "en"), ("es-MX", "en-es-it-pt", "es"),
            ("it", "en-es-it-pt", "it"), ("pt_BR", "en-es-it-pt", "pt"),
            ("fr", "fr-de", "fr"), ("de-AT", "fr-de", "de"),
            ("ja-JP", "ja", "ja"), ("ko", "ko", "ko"),
            ("ru", "en-ru-uk", "ru"), ("uk-UA", "en-ru-uk", "uk")
        ] {
            let match = TinyASRModelPack.match(locale)
            precondition(match?.pack.remoteFileName == "\(id).tzf.gz" && match?.lang == lang, locale)
        }
        let url = URL(fileURLWithPath: "/model")
        func ready(_ language: String?, _ vad: URL?, _ model: URL?) -> Bool {
            TinyASRAssets.resolve(language: language, vad: vad, paragraphs: nil) { _ in
                model.map { TinyASRModelFile(url: $0, bytes: 1024) }
            } != nil
        }
        precondition(!ready(nil, url, url) && !ready("xx", url, url))
        precondition(!ready("en", nil, url) && !ready("en", url, nil))
        precondition(ready("en", url, url)) // TinyPar is optional
        let english = TinyASRModelPack.match("en-US", installed: { $0 == "en-ru-uk" })
        precondition(english?.pack.id == "en-ru-uk" && english?.lang == "en")
        precondition(TinyASRModelPack.match("en", installed: { _ in true })?.pack.id == "en-es-it-pt")
        let installed = TinyASRModelFile(url: url, bytes: 1024)
        let alternate = TinyASRAssets.resolve(language: "en", vad: url, paragraphs: nil) {
            $0 == "en-ru-uk" ? installed : nil
        }
        precondition(alternate?.model.installationID == installed.installationID)
        precondition(TinyASRModelPack.all.allSatisfy { !$0.downloadURL.path.contains("/main/") })
        print("PASS language pack selection, installed English alternative and system fallback")

        let now = Date(timeIntervalSince1970: 123)
        var auto = TinyASRAutomaticDownloads()
        auto.failed("zh", now: now)
        precondition(!auto.allows("zh", now: now.addingTimeInterval(59)))
        precondition(auto.allows("zh", now: now.addingTimeInterval(60)))
        auto.suppress("zh")
        precondition(!auto.allows("zh", now: now.addingTimeInterval(3600)))
        precondition(auto.allows("ja", now: now))
        precondition(TinyASRAutomaticDownloads().allows("zh", now: now))
        print("PASS transient retry cooldown and session suppression")

        let pcm = try TinyASRAudio.samples(from: wav(rate: 16_000, channels: 1, samples: [.min, 0, .max]))
        precondition(pcm == [-1, 0, 32767.0 / 32768])
        for rate in [24_000, 44_100, 48_000] {
            let stereo = (0..<(rate / 10)).flatMap { _ in [Int16(0), Int16(16384)] }
            let result = try TinyASRAudio.samples(from: wav(rate: rate, channels: 2, samples: stereo))
            precondition(result.count == 1600 && result.allSatisfy { abs($0 - 0.25) < 0.0001 })
        }
        // Preserve a speech-band tone and suppress aliasing from 12 kHz.
        for rate in [48_000, 96_000, 192_000] {
            for hz in [440, 12_000] {
                let step = 2 * Double.pi * Double(hz) / Double(rate)
                let tone = (0..<(rate / 10)).map { Int16(20_000 * sin(Double($0) * step)) }
                let out = try TinyASRAudio.samples(from: wav(rate: rate, channels: 1, samples: tone))
                precondition(out.count == 1_600)
                let peak = out.dropFirst(16).dropLast(16).map(abs).max()!
                precondition(hz == 440 ? peak > 0.59 : peak < 0.01, "rate \(rate), Hz \(hz), peak \(peak)")
            }
        }
        let truncated = wav(rate: 16_000, channels: 1, samples: [1, 2]).dropLast()
        precondition((try? TinyASRAudio.samples(from: truncated)) == nil)
        print("PASS PCM16, mono downmix, resampling, low-pass and truncation")

        var transcript = TinyASRTranscript()
        for json in [
            #"[{"text":"Hello,","start":0.08,"end":0.32}]"#,
            #"[{"text":"world!"},{"text":"你"},{"text":"好","join":true}]"#,
            #"[{"text":"。","join":true},{"text":"\n","join":true}]"#,
            #"[{"text":"One","join":true},{"text":"line"},{"text":"\n\n","join":true}]"#,
            #"[{"text":"下","join":true},{"text":"段","join":true}]"#
        ] { try transcript.append(piece: Data(json.utf8)) }
        precondition(transcript.text == "Hello, world! 你好。\nOne line\n\n下段")
        precondition((try? transcript.append(piece: Data("[{}]".utf8))) == nil)
        print("PASS JSON words across chunks, join and TinyPar breaks")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = dir.appendingPathComponent("pack.tzf")
        for version in 1...7 {
            try Data("TZF\(version)".utf8).write(to: model)
            try TinyASRModelFile.validateHeader(model)
        }
        for header in ["", "TZF", "TZF0", "TZF8", "TZFX", "BAD7"] {
            try Data(header.utf8).write(to: model)
            do {
                try TinyASRModelFile.validateHeader(model)
                preconditionFailure("accepted \(header)")
            } catch is TinyASRInvalidModel {}
        }
        for message in ["model file: truncated", "model file: unknown language set",
                        "not a tinyasr model file (TZF1/TZF2)", "this model does not have the language given: en"] {
            precondition(TinyASRInvalidModel.isModelError(message))
        }
        for message in ["model file: cannot open", "model file: cannot stat", "not an ONNX model",
                        "vad file: cannot read", "silero_vad.onnx: weights not found", "no language given: "] {
            precondition(!TinyASRInvalidModel.isModelError(message))
        }
        print("PASS TZF1–7 format check and model error classification")
        let source = dir.appendingPathComponent("pack.gz")
        let output = dir.appendingPathComponent("model")
        let bytes = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        let gzip = gzopen(source.path, "wb")!
        let written = bytes.withUnsafeBytes { gzwrite(gzip, $0.baseAddress, UInt32($0.count)) }
        let status = gzclose(gzip)
        precondition(written == bytes.count && status == Z_OK)
        try TinyASRGzip.decompress(source, to: output)
        let decoded = try Data(contentsOf: output)
        precondition(decoded == bytes)
        let valid = try Data(contentsOf: source)
        var damaged = valid
        damaged[damaged.count - 8] ^= 1
        for bad in [Data("not gzip".utf8), valid.dropLast(5), damaged] {
            try bad.write(to: source)
            let temp = dir.appendingPathComponent(UUID().uuidString)
            precondition((try? TinyASRGzip.decompress(source, to: temp)) == nil)
        }
        try valid.write(to: source)
        do {
            try TinyASRGzip.decompress(source, to: dir.appendingPathComponent("cancelled")) { true }
            preconditionFailure("cancellation ignored")
        } catch is CancellationError {}
        print("PASS multi-buffer gzip, bad header, truncation, CRC and cancellation")
    }

    // Compile the shipping panel's pure state transitions without SwiftUI or a microphone.
    private static func testVoiceSegments() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let panel = try String(contentsOf: ios.appendingPathComponent("Views/Chat/Voice/VoiceInputPanel.swift"),
                               encoding: .utf8)
        func slice(_ start: String, _ end: String) -> String {
            let begin = panel.range(of: start)!.lowerBound
            let finish = panel.range(of: end, range: begin..<panel.endIndex)!.lowerBound
            return String(panel[begin..<finish])
        }
        let code = """
        import Foundation
        \(slice("struct VoiceTranscriptOrder {", "// MARK: - Recognition languages"))
        enum SegmentEndReason { case maxLengthReached, silenceDetected, manualFlush }
        struct Mic { var isCapturing = true }
        let vad = Mic(), drainingCapture = false, pendingSegments: [Data] = []
        var pendingTranscriptions = 0, speechAwaitingSegment = true
        \(slice("var hasUntranscribedAudio: Bool {", "/// Speech was detected"))
        \(slice("private func handleSegment(", "guard !audioData.isEmpty")) }
        handleSegment(Data([1]), reason: .maxLengthReached)
        // The first 59 s have finished transcribing. Only the tail is outstanding.
        precondition(hasUntranscribedAudio)
        handleSegment(Data([2]), reason: .maxLengthReached)
        precondition(hasUntranscribedAudio)
        handleSegment(Data([3]), reason: .manualFlush)
        precondition(!hasUntranscribedAudio)
        speechAwaitingSegment = true
        handleSegment(Data([4]), reason: .silenceDetected)
        precondition(!hasUntranscribedAudio)

        var order = VoiceTranscriptOrder()
        let a = order.reserve(), b = order.reserve(), c = order.reserve()
        precondition(order.finish(b, text: "B") == nil)
        precondition(order.finish(c, text: "C") == nil)
        precondition(order.finish(a, text: "A") == "A B C")
        let failed = order.reserve(), later = order.reserve()
        precondition(order.finish(later, text: "tail") == nil)
        precondition(order.finish(failed, text: nil) == "tail")
        let next = order.reserve()
        precondition(order.finish(next, text: "next") == "next")

        struct Session {
            \(slice("private var transcriptOrder = VoiceTranscriptOrder()", "    #if DEBUG"))
            mutating func resetWithBufferedText() {
                _ = transcriptOrder.reserve()
                let slot = transcriptOrder.reserve()
                precondition(transcriptOrder.finish(slot, text: "old") == nil)
                transcriptGeneration += 1
                let fresh = transcriptOrder.reserve()
                precondition(transcriptOrder.finish(fresh, text: "fresh") == "fresh")
            }
        }
        var session = Session()
        session.resetWithBufferedText()

        // Speech permission denied and no Apple locales. The local picker
        // can still persist every supported language, including both scripts.
        enum SFSpeechRecognizer { static func supportedLocales() -> Set<Locale> { [] } }
        final class UserDefaults {
            static let standard = UserDefaults()
            var values: [String: String] = [:]
            func string(forKey key: String) -> String? { values[key] }
            func set(_ value: String, forKey key: String) { values[key] = value }
        }
        \(slice("enum VoiceLanguages {", "// MARK: - [T-voice-asr-stall-skip] User-skippable"))
        for code in ["zh-CN", "zh-TW", "zh-HK", "en-US", "ja-JP", "ko-KR", "de-DE", "uk-UA"] {
            precondition(VoiceLanguages.options.contains { $0.code == code })
            VoiceLanguages.lastUsed = code
            precondition(VoiceLanguages.lastUsed == code)
        }
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "-"]
        let pipe = Pipe()
        process.standardInput = pipe
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data(code.utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
        print("PASS continuous capture after 59s, ordered transcript, failed segment release and reset")
        print("PASS local language selection without Apple recognizer locales")
    }

    private static func wav(rate: Int, channels: Int, samples: [Int16]) -> Data {
        var data = Data()
        func string(_ s: String) { data.append(contentsOf: s.utf8) }
        func write<T: FixedWidthInteger>(_ x: T) {
            withUnsafeBytes(of: x.littleEndian) { data.append(contentsOf: $0) }
        }
        string("RIFF"); write(UInt32(46 + samples.count * 2)); string("WAVE")
        string("JUNK"); write(UInt32(1)); write(UInt16(0)) // odd-sized chunk + padding
        string("fmt "); write(UInt32(16)); write(UInt16(1)); write(UInt16(channels))
        write(UInt32(rate)); write(UInt32(rate * channels * 2)); write(UInt16(channels * 2)); write(UInt16(16))
        string("data"); write(UInt32(samples.count * 2))
        for sample in samples { write(sample) }
        return data
    }
}
