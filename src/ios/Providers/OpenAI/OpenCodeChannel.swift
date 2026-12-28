import Foundation

/// Bridges the main-actor session ID to request builders on other executors.
/// The lock makes draft promotion visible on the next request.
final class OpenCodeSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?

    init(_ initial: String? = nil) { _value = initial }

    var value: String? {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

/// OpenCode Go uses a stable x-opencode-session header for prompt caching.
/// The provider factory checks the instance host. Resolve the ID on each
/// request because the first send promotes a draft to a saved session.
enum OpenCodeChannel {

    /// The header OpenCode Go requires on every request.
    /// Lowercase per their docs; HTTP header names are case-insensitive.
    static let sessionHeader = "x-opencode-session"

    /// Registrable domain of the service. Matched exactly or as `*.opencode.ai`.
    private static let serviceHost = "opencode.ai"

    /// Match opencode.ai or a subdomain after adding a scheme if needed.
    /// Check the label boundary because a substring test fires for unrelated
    /// hosts such as opencode.ai.example.org and could leak the session ID.
    static func looksLikeOpenCodeBaseURL(_ base: String?) -> Bool {
        guard let raw = base?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return false }
        let withScheme = raw.contains("://") ? raw : "https://" + raw
        guard let host = URLComponents(string: withScheme)?.host?.lowercased(),
              !host.isEmpty else { return false }
        return host == serviceHost || host.hasSuffix("." + serviceHost)
    }

    /// Draft IDs change after persistence and would split the prompt cache.
    static func normalizedSessionId(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty,
              !s.hasPrefix(Self.draftSessionPrefix) else { return nil }
        return s
    }

    static let draftSessionPrefix = "__new__"

    /// Requests outside a chat still need an ID. Never use one for a live chat.
    static func oneOffSessionId() -> String { UUID().uuidString }

    /// Resolve each request's session ID and preserve existing header hooks.
    /// A provider may have been constructed before its chat was persisted.
    @discardableResult
    static func attach(to provider: OpenAIProvider,
                       resolveSessionId: @escaping @Sendable () -> String?) -> OpenAIProvider {
        let existing = provider.perRequestHeaders
        provider.perRequestHeaders = { body in
            var headers = existing?(body) ?? [:]
            if headers[sessionHeader] == nil,
               let sid = normalizedSessionId(resolveSessionId()) {
                headers[sessionHeader] = sid
            }
            return headers
        }
        return provider
    }
}
