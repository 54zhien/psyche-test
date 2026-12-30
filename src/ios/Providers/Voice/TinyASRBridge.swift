import Foundation
#if os(iOS)
import UIKit
#endif

/// tinyasr_file_next returns an array of final words, not session events.
/// A missing join means a space even across pieces. TinyPar emits newline words.
struct TinyASRTranscript {
    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    private(set) var text = ""

    mutating func append(piece: Data) throws {
        for word in try JSONDecoder().decode([Word].self, from: piece) where !word.text.isEmpty {
            if !text.isEmpty, word.join != true, !text.hasSuffix("\n"), !word.text.hasPrefix("\n") {
                text.append(" ")
            }
            text.append(word.text)
        }
    }
}

enum TinyASRAudio {
    // VoiceActivityDetector writes interleaved, little-endian PCM16 at the capture rate.
    static func samples(from wav: Data) throws -> [Float] {
        try wav.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func u16(_ i: Int) -> Int { Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt16.self))) }
            func u32(_ i: Int) -> Int { Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            let invalid = CocoaError(.fileReadCorruptFile)
            guard bytes.count >= 12, u32(0) == 0x46464952, u32(8) == 0x45564157 else { throw invalid } // RIFF / WAVE
            let end = u32(4) + 8
            guard end <= bytes.count else { throw invalid }
            var offset = 12, rate = 0, channels = 0
            var data: Range<Int>?
            while offset + 8 <= end {
                let tag = u32(offset), size = u32(offset + 4)
                offset += 8
                guard size <= end - offset else { throw invalid }
                switch tag {
                case 0x20746D66: // fmt
                    guard size >= 16, u16(offset) == 1, u16(offset + 14) == 16 else { throw invalid }
                    channels = u16(offset + 2)
                    rate = u32(offset + 4)
                    guard (1...8).contains(channels), (8_000...192_000).contains(rate),
                          u16(offset + 12) == channels * 2 else { throw invalid }
                case 0x61746164: // data
                    data = offset..<(offset + size)
                default: break
                }
                offset += size + (size & 1)
            }
            guard let data, !data.isEmpty, channels > 0, data.count % (2 * channels) == 0 else { throw invalid }
            var mono = [Float]()
            mono.reserveCapacity(data.count / (2 * channels))
            for frame in stride(from: data.lowerBound, to: data.upperBound, by: 2 * channels) {
                var sum = 0
                for channel in 0..<channels {
                    sum += Int(Int16(truncatingIfNeeded: u16(frame + channel * 2)))
                }
                mono.append(Float(sum) / (32768 * Float(channels)))
            }
            return rate == 16_000 ? mono : resample(mono, rate: rate)
        }
    }

    // A windowed sinc low-pass keeps frequencies above 8 kHz out of the speech band.
    // Cache coefficients by fractional offset (one phase at 48 kHz, two at 24 kHz).
    private static func resample(_ input: [Float], rate: Int) -> [Float] {
        let cutoff = min(1, 16_000.0 / Double(rate))
        // Keep the filter window wide enough in output samples at 96/192 kHz.
        let radius = max(16, Int(ceil(8 * Double(rate) / 16_000)))
        var phases = [Int: [Float]]()
        let count = max(1, (input.count * 16_000 + rate / 2) / rate)
        var output = [Float]()
        output.reserveCapacity(count)
        for i in 0..<count {
            let (center, phase) = (i * rate).quotientAndRemainder(dividingBy: 16_000)
            if phases[phase] == nil {
                let coefficients = (1 - radius...radius).map { tap -> Double in
                    let x = Double(tap) - Double(phase) / 16_000
                    let angle = Double.pi * x * cutoff
                    let sinc = angle == 0 ? 1 : sin(angle) / angle
                    return sinc * (1 + cos(Double.pi * x / Double(radius)))
                }
                let sum = coefficients.reduce(0, +)
                phases[phase] = coefficients.map { Float($0 / sum) }
            }
            var value: Float = 0
            for (j, weight) in phases[phase]!.enumerated() {
                let index = max(0, min(input.count - 1, center + j + 1 - radius))
                value += input[index] * weight
            }
            output.append(max(-1, min(1, value)))
        }
        return output
    }
}

#if os(iOS) || TINYASR_NATIVE_TEST
// Serialize file sessions and model lifetime off the main actor. No suspension
// points while the C API borrows a model or an output string.
actor TinyASRBridge {
    static let shared = TinyASRBridge()
    private var loaded: (model: TinyASRModelFile, models: OpaquePointer)?

    private init() {
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: nil) { _ in
            Task { await TinyASRBridge.shared.unload() }
        }
        #endif
    }

    func unload(model: TinyASRModelFile? = nil) {
        guard let loaded, model == nil || loaded.model.installationID == model?.installationID else { return }
        tinyasr_free(loaded.models)
        self.loaded = nil
    }

    private func modelError(_ error: [CChar]) -> Error {
        let message = String(cString: error)
        if TinyASRInvalidModel.isModelError(message) { return TinyASRInvalidModel(reason: message) }
        return VoiceProviderError.parseError("TinyASR: \(message)")
    }

    private func openModel(_ url: URL, vad: URL) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 512)
        guard let models = tinyasr_load_file(url.path, vad.path, &error, error.count) else {
            throw modelError(error)
        }
        return models
    }

    // Run before atomic publication, serialized with inference, off the main actor.
    func validate(model: URL, vad: URL, pack: TinyASRModelPack) throws {
        let models = try openModel(model, vad: vad)
        defer { tinyasr_free(models) }
        let languages = (0..<tinyasr_lang_count(models)).compactMap { index in
            tinyasr_lang(models, index).map { String(cString: $0) }
        }
        let expected = pack.id == "zh" ? ["zh-Hans", "zh-Hant"] : pack.languageCodes
        guard expected.allSatisfy(languages.contains) else {
            throw TinyASRInvalidModel(reason: "TinyASR language mismatch for \(pack.id)")
        }
    }

    private func load(_ assets: TinyASRAssets) throws -> OpaquePointer {
        if let loaded, loaded.model.installationID == assets.model.installationID { return loaded.models }
        unload()
        let models = try openModel(assets.model.url, vad: assets.vad)
        var error = [CChar](repeating: 0, count: 512)
        if let path = assets.paragraphs?.path, tinyasr_set_para_file(models, path, &error, error.count) != 1 {
            VoiceLog.log("TinyPar unavailable, continuing without paragraph formatting: \(String(cString: error))")
        }
        let workers = UInt32(min(4, ProcessInfo.processInfo.activeProcessorCount))
        tinyasr_set_parallel_for(models, PsycheTinyASRParallelFor, nil, workers)
        loaded = (assets.model, models)
        return models
    }

    func transcribe(wav: Data, assets: TinyASRAssets, prompt: String?) throws -> String {
        try Task.checkCancellation()
        let samples = try TinyASRAudio.samples(from: wav)
        let models = try load(assets)
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models, assets.lang, 0, &error, error.count) else {
            throw modelError(error)
        }
        defer { tinyasr_file_free(file) }
        if let prompt, !prompt.isEmpty { tinyasr_file_set_context(file, prompt, nil, nil, 0) }
        var transcript = TinyASRTranscript()
        func drain() throws {
            while let piece = tinyasr_file_next(file) {
                try Task.checkCancellation()
                try transcript.append(piece: Data(bytes: piece, count: strlen(piece)))
            }
        }
        try samples.withUnsafeBufferPointer { buffer in
            let chunk = 16_000
            for start in stride(from: 0, to: buffer.count, by: chunk) {
                try Task.checkCancellation()
                tinyasr_file_push(file, buffer.baseAddress!.advanced(by: start), min(chunk, buffer.count - start))
                try drain()
            }
        }
        tinyasr_file_finish(file)
        try drain()
        try Task.checkCancellation()
        return transcript.text
    }
}
#endif
