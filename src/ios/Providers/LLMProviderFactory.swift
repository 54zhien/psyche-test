import Foundation
import UIKit
import CryptoKit

/// Shared factory for creating LLMProvider instances from a ModelEntry.
/// Used by both the agent loop (AIChatViewModel) and psyche-model-use offload bridge.
@MainActor
enum LLMProviderFactory {

    enum FactoryError: Error {
        case noInstance
        case noCredentials
        case voiceOnlyProvider
    }

    /// Create an LLMProvider for the given entry, looking up its ProviderInstance and credentials.
    /// - Parameter sessionId: the conversation this provider serves. Only used
    ///   by the OpenCode channel, where a request without one is a hard 400.
    ///   A call that belongs to no conversation passes
    ///   `OpenCodeChannel.oneOffSessionId()`.
    ///
    ///   [T-opencode-every-entry] Deliberately has no default: a `= nil`
    ///   default is how side paths ended up sending no id at all.
    ///
    ///   Prefer `makeProvider(for:resolveSessionId:)` for anything attached to a
    ///   live conversation: a fixed value here is captured once, and a draft's
    ///   promotion to a real session would not be picked up.
    static func makeProvider(for entry: ModelEntry, sessionId: String?) async throws -> any LLMProvider {
        try await makeProvider(for: entry, resolveSessionId: { sessionId })
    }

    /// Use this overload for live chats. Drafts can acquire a session ID
    /// between provider construction and the first OpenCode request.
    static func makeProvider(for entry: ModelEntry,
                             resolveSessionId: @escaping @Sendable () -> String?) async throws -> any LLMProvider {
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: entry.providerInstanceId) else {
            throw FactoryError.noInstance
        }
        guard !ProviderOAuthAvailability.needsConfiguration(instance) else {
            throw LLMError.providerError(message: ProviderOAuthAvailability.unavailableMessage(instance.providerType))
        }
        // Keep session routing and model overrides consistent across OpenAI providers.
        func finish(_ p: OpenAIProvider) -> OpenAIProvider {
            if instance.isOpenCodeChannel {
                OpenCodeChannel.attach(to: p, resolveSessionId: resolveSessionId)
            }
            return applyModelOverrides(p, entry: entry)
        }
        let openCode = finish
        switch instance.providerType {
        case .anthropic:
            return makeAnthropicProvider(instance: instance, model: entry.model)
        case .gemini:
            return await makeGeminiProvider(instance: instance, model: entry.model)
        case .openAI:
            return openCode(makeOpenAIProvider(instance: instance, model: entry.model))
        case .antigravity:
            return await makeAntigravityProvider(instance: instance, model: entry.model)
        case .openRouter:
            return openCode(makeOpenRouterProvider(instance: instance, model: entry.model))
        case .openAIResponses:
            return openCode(makeOpenAIResponsesProvider(instance: instance, model: entry.model))
        case .xAI:
            return openCode(makeXAIProvider(instance: instance, model: entry.model))
        case .kimiCode:
            return openCode(makeKimiProvider(instance: instance, model: entry.model))
        case .githubCopilot:
            return openCode(makeCopilotProvider(instance: instance, model: entry.model))
        case .unsupported:
            throw FactoryError.voiceOnlyProvider
        }
    }

    /// Enable Azure's URL and api-key header for instances that opted in.
    @discardableResult
    static func applyAzure(_ provider: OpenAIProvider, instance: ProviderInstance) -> OpenAIProvider {
        if instance.azureMode { provider.isAzure = true }
        return provider
    }

    /// Apply the selected entry's sampling, body and header overrides last.
    /// Authentication, routing and encoding headers remain provider-owned.
    @discardableResult
    static func applyModelOverrides(_ provider: OpenAIProvider, entry: ModelEntry) -> OpenAIProvider {
        let o = entry.overrides
        if let headers = o.customHeaders, !headers.isEmpty {
            for (k, v) in headers where !isReservedOverrideHeader(k) {
                provider.extraHeaders[k] = v
            }
        }
        if let t = o.temperature { provider.overrideTemperature = t }
        if let p = o.topP { provider.overrideTopP = p }
        if let extra = o.extraBodyParams, !extra.isEmpty {
            provider.overrideExtraBody = extra
        }
        return provider
    }

    /// Reserve credentials, protocol version, routing and body metadata.
    static func isReservedOverrideHeader(_ name: String) -> Bool {
        let reserved: Set<String> = [
            "authorization", "api-key", "x-api-key", "anthropic-version",
            "content-type", "content-length", "host",
        ]
        return reserved.contains(name.lowercased())
    }

    @discardableResult
    static func applyCustomUserAgent(_ provider: OpenAIProvider, instance: ProviderInstance) -> OpenAIProvider {
        // OAuth (Codex) requires its own `codex_cli_rs/...` UA — never touch it.
        guard !provider.isOAuth else { return provider }
        // A user-set per-provider custom UA wins (only honored for
        // custom-base proxy/relay instances, per supportsCustomUserAgent).
        if instance.supportsCustomUserAgent, let ua = instance.effectiveCustomUserAgent {
            provider.extraHeaders["User-Agent"] = ua
            return provider
        }
        // Expose the marketing version unless the provider already set its agent.
        if provider.extraHeaders["User-Agent"] == nil {
            provider.extraHeaders["User-Agent"] = PsycheUserAgent.default
        }
        return provider
    }

    // MARK: - Per-Provider Builders

    static func makeAnthropicProvider(instance: ProviderInstance, model: LLMModel) -> AnthropicProvider {
        let customBase = instance.effectiveCustomBaseURL
        let appendV1 = instance.appendV1Suffix
        // Only custom-base Anthropic-compat (proxy/relay) instances get a custom UA.
        // The OAuth (Claude Code) path below is deliberately excluded — its required
        // `claude-cli/...` UA is set in OAuthURLProtocol and must not be overridden.
        let ua = instance.supportsCustomUserAgent ? instance.effectiveCustomUserAgent : nil
        switch instance.credentialType {
        case .apiKey:
            let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
            // No user custom UA → send the app default (Psyche/<marketing>) so the
            // SDK (which sets no UA itself) doesn't fall back to URLSession's
            // build-number default. OAuth branches below keep nil so the
            // claude-cli UA set in OAuthURLProtocol is preserved.
            return AnthropicProvider(apiKey: key, model: model, basePath: customBase, appendV1Suffix: appendV1, customUserAgent: ua ?? PsycheUserAgent.default)
        case .oauth:
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return AnthropicProvider(manualToken: manualToken, model: model, basePath: customBase, appendV1Suffix: appendV1, customUserAgent: ua)
            }
            let iid = instance.id
            return AnthropicProvider(
                oauthTokenProvider: {
                    guard AnthropicProvider.claudeCodeSystemPrompt != nil else {
                        throw LLMError.providerError(message: AppLocalized(
                            "This build keeps your Claude Code credentials but cannot use them. Use an Anthropic API key or a bearer token."))
                    }
                    return try await ClaudeOAuthManager.shared.validAccessToken(instanceId: iid)
                },
                model: model,
                basePath: customBase,
                appendV1Suffix: appendV1,
                quotaInstanceId: iid
            )
        }
    }

    static func makeGeminiProvider(instance: ProviderInstance, model: LLMModel) async -> GeminiProvider {
        let customBase = instance.effectiveCustomBaseURL
        switch instance.credentialType {
        case .apiKey:
            let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
            return GeminiProvider(apiKey: key, model: model, customBasePath: customBase)
        case .oauth:
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return GeminiProvider(apiKey: manualToken, model: model, customBasePath: customBase)
            }
            let iid = instance.id
            if GeminiOAuthManager.shared.gcpProjectID(instanceId: iid) == nil {
                await GeminiOAuthManager.shared.discoverProjectIfNeeded(instanceId: iid)
            }
            let provider = GeminiProvider(
                oauthTokenProvider: { try await GeminiOAuthManager.shared.validAccessToken(instanceId: iid) },
                model: model,
                customBasePath: customBase
            )
            provider.gcpProjectID = GeminiOAuthManager.shared.gcpProjectID(instanceId: iid)
            return provider
        }
    }

    static func makeOpenAIProvider(instance: ProviderInstance, model: LLMModel) -> OpenAIProvider {
        let customBase = instance.effectiveCustomBaseURL
        let appendV1 = instance.appendV1Suffix
        // Mistral's chat-completions endpoint rejects `max_completion_tokens`
        // (newer OpenAI parameter name) and `stream_options` with HTTP 422,
        // and ALSO rejects the `reasoning: {effort: …}` body. Reuse the
        // OpenRouter `max_tokens` body builder via `useOpenRouterCompat`
        // (it switches max_tokens + drops stream_options at once) but mark
        // `isMistral` so the agent loop skips the OpenRouter thinking-param
        // auto-inject.
        let isMistral = (customBase ?? "").lowercased().contains("mistral.ai")
        func configure(_ p: OpenAIProvider) -> OpenAIProvider {
            if isMistral {
                p.useOpenRouterCompat = true
                p.isMistral = true
            }
            // [T-thinking-rules-phase2] Carry the instance id so the thinking resolver can
            // load this provider's user-authored rules. Set for every OpenAI-family
            // provider, not just Mistral.
            p.providerInstanceId = instance.id
            return p
        }
        switch instance.credentialType {
        case .apiKey:
            let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
            return applyAzure(applyCustomUserAgent(configure(OpenAIProvider(apiKey: key, model: model, customBaseURL: customBase, appendV1Suffix: appendV1)), instance: instance), instance: instance)
        case .oauth:
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return applyCustomUserAgent(configure(OpenAIProvider(apiKey: manualToken, model: model, customBaseURL: customBase, appendV1Suffix: appendV1)), instance: instance)
            }
            let iid = instance.id
            let provider = OpenAIProvider(
                oauthTokenProvider: { try await CodexOAuthManager.shared.validAccessToken(instanceId: iid) },
                model: model
            )
            provider.customBaseURL = customBase
            provider.appendV1Suffix = appendV1
            provider.codexAccountId = CodexOAuthManager.shared.accountId(instanceId: iid)
            provider.quotaInstanceId = iid
            return provider
        }
    }

    static func makeOpenRouterProvider(instance: ProviderInstance, model: LLMModel) -> OpenAIProvider {
        let key: String
        if instance.credentialType == .oauth,
           let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
            key = manualToken
        } else {
            key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
        }
        let customBase = instance.effectiveCustomBaseURL
        let provider = OpenAIProvider(apiKey: key, model: model, customBaseURL: customBase ?? "https://openrouter.ai/api", appendV1Suffix: customBase == nil)
        provider.extraHeaders = [
            "HTTP-Referer": "https://github.com/imnotzhien/Psyche",
            "X-Title": "Psyche App",
        ]
        provider.useOpenRouterCompat = true
        return applyCustomUserAgent(provider, instance: instance)
    }

    static func makeOpenAIResponsesProvider(instance: ProviderInstance, model: LLMModel) -> OpenAIProvider {
        let customBase = instance.effectiveCustomBaseURL
        let appendV1 = instance.appendV1Suffix
        // Both credential types are valid for Responses API instances
        // (e.g. an OpenAI2 instance configured with the user's Codex
        // OAuth login). Previously this branch only loaded an API key
        // and silently produced an empty-auth request when the user had
        // OAuth-only credentials — that's the model-use "Codex model
        // call fails" case (T-model-use-codex-responses-api-34889).
        switch instance.credentialType {
        case .apiKey:
            let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
            let provider = OpenAIProvider(apiKey: key, model: model, customBaseURL: customBase, appendV1Suffix: appendV1)
            provider.forceResponsesAPI = true
            return applyAzure(applyCustomUserAgent(provider, instance: instance), instance: instance)
        case .oauth:
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                let provider = OpenAIProvider(apiKey: manualToken, model: model, customBaseURL: customBase, appendV1Suffix: appendV1)
                provider.forceResponsesAPI = true
                return applyCustomUserAgent(provider, instance: instance)
            }
            let iid = instance.id
            let provider = OpenAIProvider(
                oauthTokenProvider: { try await CodexOAuthManager.shared.validAccessToken(instanceId: iid) },
                model: model
            )
            provider.customBaseURL = customBase
            provider.appendV1Suffix = appendV1
            provider.forceResponsesAPI = true
            provider.codexAccountId = CodexOAuthManager.shared.accountId(instanceId: iid)
            provider.quotaInstanceId = iid
            return provider
        }
    }

    /// Kimi Code / Coding Plan — OpenAI-compatible coding upstream reached with
    /// the device-code OAuth bearer. Mirrors makeXAIProvider (custom base +
    /// OAuth bearer through OpenAIProvider).
    /// [T-copilot-provider] GitHub Copilot. UNOFFICIAL — see CopilotConstants.
    ///
    /// Rides `OpenAIProvider` because the chat surface below
    /// `api.githubcopilot.com` is OpenAI-compatible; what is Copilot-specific is
    /// the credential and a fixed set of headers, and both have a seam here
    /// already (`oauthTokenProvider`, `extraHeaders`).
    ///
    /// The token closure returns the SHORT-LIVED session token, minting one from
    /// the stored GitHub token whenever the cached one is near expiry — so the
    /// two-layer lifetime is invisible above this line.
    ///
    /// The headers applied here are the static ones. `X-Initiator` and
    /// `Copilot-Vision-Request` genuinely vary per request, and this builder
    /// cannot see the message list; they are handled at the request site rather
    /// than pinned to a wrong constant value here.
    ///
    /// [T-copilot-per-request-headers] That request site is now real. The
    /// closure below is called by the OpenAI request builders with the outgoing
    /// body, which is the first point that knows whether this turn is
    /// agent-driven and whether images are attached. Before this, the per-request
    /// headers were computed by a function nothing called, so they never shipped.
    static func makeCopilotProvider(instance: ProviderInstance, model: LLMModel) -> OpenAIProvider {
        let iid = instance.id
        let provider = OpenAIProvider(
            oauthTokenProvider: { try await CopilotOAuthManager.shared.validSessionToken(instanceId: iid) },
            model: model
        )
        provider.customBaseURL = instance.effectiveCustomBaseURL ?? CopilotConstants.apiBaseURL
        // Endpoints are `/chat/completions` and `/models` directly under the
        // host — no `/v1` segment, unlike most OpenAI-compatible vendors.
        provider.appendV1Suffix = false
        provider.extraHeaders.merge(CopilotConstants.baseHeaders) { _, new in new }
        provider.perRequestHeaders = { body in
            CopilotConstants.perRequestHeaders(forBody: body)
        }
        return provider
    }

    static func makeKimiProvider(instance: ProviderInstance, model: LLMModel) -> OpenAIProvider {
        let customBase = instance.effectiveCustomBaseURL ?? "https://api.kimi.com/coding"
        // The default Kimi coding base is `…/coding` WITHOUT `/v1`; the real
        // endpoints are `/coding/v1/chat/completions` and `/coding/v1/models`
        // (verified: `/coding/chat/completions` 404s, `/coding/v1/…` needs auth).
        // So append `/v1` for the default base; a user-supplied custom base keeps
        // their own appendV1 preference.
        let appendV1 = instance.effectiveCustomBaseURL == nil ? true : instance.appendV1Suffix
        switch instance.credentialType {
        case .apiKey:
            let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
            return applyCustomUserAgent(OpenAIProvider(apiKey: key, model: model, customBaseURL: customBase, appendV1Suffix: appendV1), instance: instance)
        case .oauth:
            // A manually-pasted bearer token has
            // to be honoured here, exactly as the Anthropic / Gemini / xAI
            // branches do. "Or Configure Manually" saves the token under
            // `manual-oauth-token` with `credentialType: .oauth`, and its own
            // footer names Kimi as the intended use case ("For third-party
            // Coding Plans (e.g. MiniMax, Kimi) … enter the API base URL and
            // bearer token manually"). Without this check the token was stored
            // and displayed as configured, then ignored: the branch went
            // straight to the device-flow manager, which found no device-flow
            // token and failed with "Kimi: no OAuth token found" — an error that
            // makes no sense to a user who just supplied one.
            if let manualToken = ProviderKeychainHelper.loadOAuthString(
                instanceId: instance.id, account: "manual-oauth-token") {
                return applyCustomUserAgent(
                    OpenAIProvider(apiKey: manualToken, model: model,
                                   customBaseURL: customBase, appendV1Suffix: appendV1),
                    instance: instance)
            }
            let iid = instance.id
            let provider = OpenAIProvider(
                oauthTokenProvider: { try await KimiOAuthManager.shared.validAccessToken(instanceId: iid) },
                model: model
            )
            provider.customBaseURL = customBase
            provider.appendV1Suffix = appendV1
            return provider
        }
    }

    static func makeXAIProvider(instance: ProviderInstance, model: LLMModel) -> OpenAIProvider {
        let customBase = instance.effectiveCustomBaseURL ?? "https://api.x.ai/v1"
        // Custom base ships with /v1 — never re-append.
        let appendV1 = instance.effectiveCustomBaseURL == nil ? false : instance.appendV1Suffix
        switch instance.credentialType {
        case .apiKey:
            let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) ?? ""
            return applyCustomUserAgent(OpenAIProvider(apiKey: key, model: model, customBaseURL: customBase, appendV1Suffix: appendV1), instance: instance)
        case .oauth:
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return applyCustomUserAgent(OpenAIProvider(apiKey: manualToken, model: model, customBaseURL: customBase, appendV1Suffix: appendV1), instance: instance)
            }
            let iid = instance.id
            let provider = OpenAIProvider(
                oauthTokenProvider: { try await XAIOAuthManager.shared.validAccessToken(instanceId: iid) },
                model: model
            )
            provider.customBaseURL = customBase
            provider.appendV1Suffix = appendV1
            return provider
        }
    }

    static func makeAntigravityProvider(instance: ProviderInstance, model: LLMModel) async -> AntigravityProvider {
        let iid = instance.id
        if AntigravityOAuthManager.shared.needsProjectDiscovery(instanceId: iid) {
            await AntigravityOAuthManager.shared.discoverProjectIfNeeded(instanceId: iid)
        }
        let provider = AntigravityProvider(
            oauthTokenProvider: { try await AntigravityOAuthManager.shared.validAccessToken(instanceId: iid) },
            model: model
        )
        provider.projectID = AntigravityOAuthManager.shared.projectID(instanceId: iid)
        if let baseURL = AntigravityOAuthManager.shared.resolvedBaseURL(instanceId: iid) {
            provider.activeBaseURL = baseURL
        }
        return provider
    }
}

/// Authorize the destination of the actual request. Restored and synchronized
/// provider configurations are not evidence of consent on this device.
@MainActor
enum AISharingAuthorization {
    enum Purpose: String {
        case conversation, image, voice
    }

    enum Failure: LocalizedError {
        case denied, unavailable
        var errorDescription: String? {
            switch self {
            case .denied: return AppLocalized("Sharing with this AI service was declined. No request was sent.")
            case .unavailable: return AppLocalized("Open and unlock Psyche to approve this AI service, then try again.")
            }
        }
    }

    private static let storageKey = "privacy.aiDestinations.v1"
    static let grantsDidChange = Notification.Name("AISharingAuthorization.grantsDidChange")
    static var hasGrants: Bool { !grants.isEmpty }
    private static var grants = Set(UserDefaults.standard.stringArray(forKey: storageKey) ?? []) {
        didSet {
            if oldValue.isEmpty != grants.isEmpty {
                NotificationCenter.default.post(name: grantsDidChange, object: nil)
            }
        }
    }
    private static var generation = 0
    private static var presenting = false
    private static var refusalVersion: [String: Int] = [:]
    private static var current: UUID?
    private static var decision: CheckedContinuation<Bool, Never>?
    private static weak var alert: UIAlertController?

    static func revokeAll() {
        generation &+= 1
        grants.removeAll()
        UserDefaults.standard.removeObject(forKey: storageKey)
        if let id = current { resolve(id, allowed: false) }
    }

    static func authorize(_ url: URL?, purpose: Purpose, model: String = "") async throws {
        try Task.checkCancellation()
        guard let url, let host = url.host?.lowercased(), !host.isEmpty,
              let scheme = url.scheme?.lowercased(), ["http", "https", "wss"].contains(scheme),
              url.user == nil, url.password == nil else { throw URLError(.badURL) }
        let origin = scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
        // Never retain credentials, signed query strings or a gateway's path.
        let identity = [origin, url.path, purpose.rawValue, model].joined(separator: "\u{0}")
        let key = Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
        if grants.contains(key) { return }
        let version = generation
        let priorRefusals = refusalVersion[key, default: 0]
        // UIKit may present just one consent sheet at a time, even in a group
        // conversation. Recheck grants after the preceding request completes.
        while presenting {
            guard ExternalEntryGate.accessible, version == generation else { throw Failure.unavailable }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        try Task.checkCancellation()
        guard version == generation, priorRefusals == refusalVersion[key, default: 0] else {
            throw Failure.denied
        }
        if grants.contains(key) { return }
        guard ExternalEntryGate.accessible,
              var presenter = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.windows
                .first(where: { $0.isKeyWindow })?.rootViewController else { throw Failure.unavailable }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIAlertController), !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil else { throw Failure.unavailable }
        let explanation: String
        switch purpose {
        case .conversation:
            explanation = AppLocalized("To generate replies and run tasks, this service and its model providers may receive conversation history, group messages, attachments, memory, and tool results, including for background tasks.")
        case .image:
            explanation = AppLocalized("To generate or edit images, this service may receive your prompts and selected images.")
        case .voice:
            explanation = AppLocalized("To transcribe or read aloud, this service may receive your recording, text, and speech settings.")
        }
        let warning = scheme == "http" ? "\n\n" + AppLocalized("This connection is not encrypted.") : ""
        let modelLabel = model.isEmpty ? "" : "\n" + String(model.prefix(128))
        let message = origin + modelLabel + "\n\n" + explanation + warning + "\n\n" +
            AppLocalized("You can revoke access in Settings > Providers.")
        let sheet = UIAlertController(title: AppLocalized("Allow sharing with this AI service?"),
                                      message: message, preferredStyle: .alert)
        let id = UUID()
        sheet.addAction(UIAlertAction(title: AppLocalized("Don't Allow"), style: .cancel) { _ in
            resolve(id, allowed: false)
        })
        sheet.addAction(UIAlertAction(title: AppLocalized("Allow"), style: .default) { _ in
            resolve(id, allowed: true)
        })
        presenting = true
        defer { presenting = false }
        let allowed = await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                current = id
                decision = reply
                alert = sheet
                presenter.present(sheet, animated: true)
                Task { @MainActor in
                    for _ in 0..<120 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        guard current == id else { return }
                        if !ExternalEntryGate.accessible || alert?.presentingViewController == nil { break }
                    }
                    resolve(id, allowed: false)
                }
            }
        } onCancel: {
            Task { @MainActor in resolve(id, allowed: false) }
        }
        guard allowed, !Task.isCancelled, version == generation, ExternalEntryGate.accessible else {
            // Requests already waiting for this same decision share its denial.
            // A later explicit retry can ask again.
            refusalVersion[key, default: 0] &+= 1
            try Task.checkCancellation()
            throw Failure.denied
        }
        grants.insert(key)
        UserDefaults.standard.set(Array(grants), forKey: storageKey)
    }

    private static func resolve(_ id: UUID, allowed: Bool) {
        guard current == id, let reply = decision else { return }
        current = nil
        decision = nil
        alert?.dismiss(animated: false)
        alert = nil
        reply.resume(returning: allowed)
    }
}

/// Never follow a model request to a different origin with the user's payload.
final class AIRequestRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = AIRequestRedirectPolicy()

    static func safeRedirect(_ task: URLSessionTask, to request: URLRequest) -> URLRequest? {
        guard let initial = task.originalRequest?.url, let destination = request.url,
              initial.host?.lowercased() == destination.host?.lowercased(),
              initial.scheme?.lowercased() == destination.scheme?.lowercased(),
              initial.port == destination.port, destination.user == nil, destination.password == nil
        else { return nil }
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.safeRedirect(task, to: request))
    }
}
