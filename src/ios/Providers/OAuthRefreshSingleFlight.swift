import Foundation

/// Keychain imports and sync deletions can run off the main actor. Serialize
/// their generation changes with the final compare-and-write, never with I/O
/// to the token endpoint. Generations survive logout and reuse of an ID.
final class OAuthCredentialState: @unchecked Sendable {
    static let shared = OAuthCredentialState()
    private let lock = NSLock()
    private var generations: [String: UInt64] = [:]
    private init() {}

    struct Login: Sendable {
        let instanceId: String
        fileprivate let generation: UInt64
    }

    // Copilot gets the instance ID only when polling starts. Capture the
    // copy-on-write generation map before requesting its device code.
    struct LoginSnapshot: Sendable {
        fileprivate let generations: [String: UInt64]

        func login(for instanceId: String) -> Login {
            Login(instanceId: instanceId, generation: generations[instanceId, default: 0])
        }
    }

    func loginSnapshot() -> LoginSnapshot {
        lock.withLock { LoginSnapshot(generations: generations) }
    }

    func beginLogin(instanceId: String) -> Login {
        loginSnapshot().login(for: instanceId)
    }

    func commitLogin(_ login: Login, data: Data, write: () -> Bool) throws -> OAuthRefreshIdentity {
        try lock.withLock {
            try Task.checkCancellation()
            let id = login.instanceId
            guard generations[id, default: 0] == login.generation else { throw CancellationError() }
            guard write() else { throw OAuthRefreshError.persistenceFailed }
            let next = login.generation + 1
            generations[id] = next
            return OAuthRefreshIdentity(instanceId: id, generation: next, data: data)
        }
    }

    @discardableResult
    func change(_ instanceIds: [String], perform: () -> Bool) -> Bool {
        guard !instanceIds.isEmpty else { return perform() }
        return lock.withLock {
            guard perform() else { return false }
            for id in instanceIds { generations[id, default: 0] += 1 }
            return true
        }
    }

    fileprivate func withGeneration<Result>(
        _ instanceId: String, _ body: (UInt64) throws -> Result
    ) rethrows -> Result {
        try lock.withLock { try body(generations[instanceId, default: 0]) }
    }
}

/// The bytes cover refresh tokens, account IDs and Copilot's GitHub token,
/// including changes from iCloud that do not pass through a local setter.
struct OAuthRefreshIdentity: Hashable, Sendable {
    let instanceId: String
    fileprivate let generation: UInt64
    fileprivate let data: Data

    fileprivate func withCurrent<Result>(read: (String) -> Data?, _ body: () throws -> Result) throws -> Result {
        try OAuthCredentialState.shared.withGeneration(instanceId) { current in
            guard current == generation, read(instanceId) == data else { throw CancellationError() }
            return try body()
        }
    }

    func saveMetadata(read: (String) -> Data?, write: () -> Bool) throws {
        try withCurrent(read: read) {
            try Task.checkCancellation()
            guard write() else { throw OAuthRefreshError.persistenceFailed }
        }
    }
}

@MainActor
struct OAuthRefreshContext<Token: Codable & Sendable> {
    let identity: OAuthRefreshIdentity
    let token: Token
    private let read: (String) -> Data?
    private let write: (String, Data) -> Bool

    static func load(
        instanceId: String,
        read: @escaping (String) -> Data?,
        write: @escaping (String, Data) -> Bool
    ) -> Self? {
        OAuthCredentialState.shared.withGeneration(instanceId) { generation in
            guard let data = read(instanceId),
                  let token = try? JSONDecoder().decode(Token.self, from: data) else { return nil }
            let identity = OAuthRefreshIdentity(instanceId: instanceId, generation: generation, data: data)
            return Self(identity: identity, token: token, read: read, write: write)
        }
    }

    private func withCurrent<Result>(_ body: () throws -> Result) throws -> Result {
        try identity.withCurrent(read: read, body)
    }

    /// Every waiter rechecks on resumption in case logout followed the commit.
    func validatedToken() throws -> Token {
        try withCurrent { token }
    }

    func refresh(
        perform: @MainActor () async throws -> Token,
        recover: @MainActor (Error) throws -> Token = { throw $0 }
    ) async throws -> Self {
        try withCurrent {}
        let refreshed: Token
        do {
            refreshed = try await perform()
        } catch {
            // A stale failure must not return a cached access token or mark
            // the next account for re-login.
            return try withCurrent {
                Self(identity: identity, token: try recover(error), read: read, write: write)
            }
        }
        let data = try JSONEncoder().encode(refreshed)
        return try withCurrent {
            guard write(identity.instanceId, data) else { throw OAuthRefreshError.persistenceFailed }
            let updated = OAuthRefreshIdentity(instanceId: identity.instanceId, generation: identity.generation, data: data)
            return Self(identity: updated, token: refreshed, read: read, write: write)
        }
    }
}

enum OAuthRefreshError: Error {
    case persistenceFailed
}

/// Join only a refresh of this exact login. A stale task may finish after a
/// re-login, but its key can neither match nor evict the new account's task.
@MainActor
final class OAuthRefreshSingleFlight<Token: Codable & Sendable> {
    typealias Context = OAuthRefreshContext<Token>
    private var inFlight: [OAuthRefreshIdentity: Task<Context, Error>] = [:]

    func hasInFlight(_ instanceId: String) -> Bool {
        OAuthCredentialState.shared.withGeneration(instanceId) { generation in
            inFlight.keys.contains { $0.instanceId == instanceId && $0.generation == generation }
        }
    }

    func run(
        _ context: Context,
        perform: @escaping @MainActor () async throws -> Token,
        recover: @escaping @MainActor (Error) throws -> Token = { throw $0 }
    ) async throws -> Token {
        let key = context.identity
        if let existing = inFlight[key] {
            return try await existing.value.validatedToken()
        }
        let task = Task { try await context.refresh(perform: perform, recover: recover) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value.validatedToken()
    }
}
