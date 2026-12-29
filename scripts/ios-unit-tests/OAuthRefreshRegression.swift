// Run with bash scripts/ios-unit-tests/ProviderDBOAuthRefreshTests.sh.
import Foundation

private struct Token: Codable, Equatable {
    let account: String
    let refresh: String
}

private typealias Context = OAuthRefreshContext<Token>

@MainActor
private final class Credentials {
    var data: Data?
    var writes = 0
    var rejectWrite = false

    func replace(_ token: Token?) {
        OAuthCredentialState.shared.change(["p"]) {
            data = token.map { try! JSONEncoder().encode($0) }
            return true
        }
    }

    func load() -> Context {
        Context.load(instanceId: "p", read: { _ in self.data }, write: { _, data in
            guard !self.rejectWrite else { return false }
            self.writes += 1
            self.data = data
            return true
        })!
    }
}

/// A controllable endpoint that can succeed even after cancellation.
@MainActor
private final class Endpoint {
    var pending: CheckedContinuation<Token, Error>?
    var joinerStarted = false

    func request() async throws -> Token {
        try await withCheckedThrowingContinuation { pending = $0 }
    }

    func waitForRequest() async {
        while pending == nil { await Task.yield() }
    }
}

@main
@MainActor
private enum OAuthRefreshRegression {
    static let a = Token(account: "A", refresh: "original")
    static let b = Token(account: "B", refresh: "original")
    static let rotated = Token(account: "A", refresh: "rotated")

    static func expectCancelled(_ request: Task<Token, Error>) async throws {
        do {
            _ = try await request.value
            preconditionFailure("stale credential returned")
        } catch is CancellationError {}
    }

    static func exerciseLogin() async throws {
        let state = OAuthCredentialState.shared
        let store = Credentials()
        let bytes = try JSONEncoder().encode(a)

        for scenario in ["logout", "instance deletion", "new login", "device authorization", "cancelled task"] {
            let start = state.loginSnapshot()
            let login = state.beginLogin(instanceId: "p")
            let endpoint = Endpoint()
            let request = Task {
                let token = try await endpoint.request()
                // Copilot does not receive the instance ID until the initial POST returns.
                let selected = scenario == "device authorization" ? start.login(for: "p") : login
                _ = try state.commitLogin(selected, data: bytes) {
                    store.writes += 1
                    store.data = bytes
                    return true
                }
                return token
            }
            await endpoint.waitForRequest()
            switch scenario {
            case "logout": store.replace(nil)
            case "instance deletion": state.change(["p"]) { true }
            case "cancelled task": request.cancel()
            default: store.replace(b)
            }
            let expected = store.data
            endpoint.pending!.resume(returning: a)
            try await expectCancelled(request)
            precondition(store.writes == 0 && store.data == expected)
            print("PASS OAuth login: \(scenario)")
        }

        let login = state.beginLogin(instanceId: "p")
        do {
            _ = try state.commitLogin(login, data: bytes) { false }
            preconditionFailure("failed Keychain write reported as a successful login")
        } catch OAuthRefreshError.persistenceFailed {}
        // The failure did not advance the generation. Exactly one retry can commit.
        let identity = try state.commitLogin(login, data: bytes) { store.data = bytes; return true }
        do {
            _ = try state.commitLogin(login, data: bytes) { preconditionFailure("login replayed") }
            preconditionFailure("same login committed twice")
        } catch is CancellationError {}
        var fields: [String] = []
        try identity.saveMetadata(read: { _ in store.data }) { fields.append("email"); return true }
        do {
            try identity.saveMetadata(read: { _ in store.data }) { false }
            preconditionFailure("failed metadata write ignored")
        } catch OAuthRefreshError.persistenceFailed {}

        for scenario in ["peer", "replacement with identical bytes", "logout"] {
            switch scenario {
            case "peer": store.data = try JSONEncoder().encode(b)
            case "logout": store.replace(nil)
            default: state.change(["p"]) { store.data = bytes; return true }
            }
            do {
                try identity.saveMetadata(read: { _ in store.data }) {
                    fields += ["project", "baseURL"]
                    return true
                }
                preconditionFailure("stale project discovery accepted")
            } catch is CancellationError {}
        }
        precondition(fields == ["email"])
        print("PASS OAuth login: persistence failure, single commit, stale email/project/base URL")
    }

    static func main() async throws {
        try await exerciseLogin()
        let store = Credentials()
        let flight = OAuthRefreshSingleFlight<Token>()

        for scenario in ["logout", "delete", "same login", "peer change", "late error"] {
            store.replace(a)
            let original = store.load()
            let endpoint = Endpoint()
            let request = Task {
                try await flight.run(original) {
                    try await endpoint.request()
                } recover: { _ in
                    preconditionFailure("stale failure ran the cached-token fallback")
                }
            }
            await endpoint.waitForRequest()
            switch scenario {
            case "logout", "late error": store.replace(nil)
            case "delete":
                // Inbound sync removes the instance without touching the blob.
                _ = await Task.detached { OAuthCredentialState.shared.change(["p"]) { true } }.value
            case "same login":
                let identical = store.data
                store.replace(nil)
                OAuthCredentialState.shared.change(["p"]) { store.data = identical; return true }
            default:
                // A peer changed the account, bypassing local generations.
                store.data = try JSONEncoder().encode(b)
            }
            let expected = store.data
            if scenario == "late error" {
                endpoint.pending!.resume(throwing: URLError(.timedOut))
            } else {
                endpoint.pending!.resume(returning: rotated)
            }
            try await expectCancelled(request)
            precondition(store.writes == 0 && store.data == expected && !flight.hasInFlight("p"))
            print("PASS OAuthRefresh: \(scenario)")
        }

        // A's late completion must not clear B's slot. A second B caller
        // joins the same request and sees the single persisted rotation.
        store.replace(a)
        let old = store.load()
        let first = Endpoint()
        let stale = Task { try await flight.run(old) { try await first.request() } }
        await first.waitForRequest()
        store.replace(b)
        precondition(!flight.hasInFlight("p"))
        let current = store.load()
        let second = Endpoint()
        let winner = Task { try await flight.run(current) { try await second.request() } }
        await second.waitForRequest()
        first.pending!.resume(returning: rotated)
        try await expectCancelled(stale)
        precondition(flight.hasInFlight("p") && store.load().token == b && store.writes == 0)
        let joiner = Task {
            second.joinerStarted = true
            return try await flight.run(store.load()) { preconditionFailure("duplicate refresh") }
        }
        while !second.joinerStarted { await Task.yield() }
        OAuthCredentialState.shared.change(["unrelated"]) { true }
        let fresh = Token(account: "B", refresh: "fresh")
        second.pending!.resume(returning: fresh)
        let results = try await [winner.value, joiner.value]
        precondition(results == [fresh, fresh] && store.writes == 1 && store.load().token == fresh)
        print("PASS OAuthRefresh: overlapping logins, slot cleanup, joining and instance isolation")

        let valid = store.load()
        let fallback = try await flight.run(valid) { throw URLError(.timedOut) } recover: { _ in valid.token }
        precondition(fallback == fresh && store.writes == 1)
        store.rejectWrite = true
        do {
            _ = try await flight.run(valid) { rotated }
            preconditionFailure("failed write reported as success")
        } catch OAuthRefreshError.persistenceFailed {}
        store.rejectWrite = false
        let committed = try await valid.refresh { b }
        store.replace(nil)
        do {
            _ = try committed.validatedToken()
            preconditionFailure("waiter returned a token after logout")
        } catch is CancellationError {}
        print("PASS OAuthRefresh: transient fallback, write failure and logout before waiter resumes")
    }
}
