import Foundation

final class TinyASRVoiceProvider: VoiceInputCapable {
    static let shared = TinyASRVoiceProvider()
    let supportsVoiceInput = true

    private init() {}

    func transcribe(_ request: VoiceInputRequest) async throws -> VoiceInputResponse {
        try Task.checkCancellation()
        let assets = await TinyASRModelManager.shared.assets(forLanguage: request.language)
        if let assets {
            do {
                let text = try await TinyASRBridge.shared.transcribe(
                    wav: request.audioData, assets: assets, prompt: request.prompt
                )
                try Task.checkCancellation()
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return VoiceInputResponse(text: text, language: assets.lang, duration: nil)
                }
                VoiceLog.log("TinyASR returned no words for \(assets.lang), using system speech")
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as TinyASRInvalidModel {
                await TinyASRModelManager.shared.invalidate(assets.model, error: error)
                VoiceLog.log("TinyASR invalid model for \(assets.lang): \(error.reason), using system speech")
            } catch {
                VoiceLog.log("TinyASR failed for \(assets.lang): \(error), using system speech")
            }
        } else {
            VoiceLog.log("TinyASR model or VAD unavailable for \(request.language ?? "auto"), using system speech")
        }

        // Also covers a model failing after capture began without Speech permission.
        try Task.checkCancellation()
        guard await SystemVoiceProvider.ensureSpeechAuthorization() else {
            throw VoiceProviderError.unsupported("Speech recognition permission not granted")
        }
        try Task.checkCancellation()
        SystemVoiceProvider.shared.prewarm(language: request.language)
        return try await SystemVoiceProvider.shared.transcribe(request)
    }
}
