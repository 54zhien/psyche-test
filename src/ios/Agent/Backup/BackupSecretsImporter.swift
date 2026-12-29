import Foundation

private let logger = AppLogger(category: "Backup")

/// Writes a package's credential section back into the Keychain
/// (docs/backup-restore-design.md §5.4).
///
/// Before this existed, `secrets.json` was
/// collected, base64'd, encrypted, decrypted on restore — and then **discarded**,
/// because nothing read it. The restore UI meanwhile said providers "may need
/// to be re-authenticated if their tokens have expired", when in truth they
/// always did. That is precisely the "provider list intact, every request 401"
/// half-restored state design §3.3 merged Providers+Credentials to prevent, and
/// it made device migration — the feature's primary purpose — silently fail.
///
/// B01 restores changed API keys and manual bearers, keeping existing OAuth
/// credentials unless the local login needs reauthentication. Environment
/// variables and MCP secrets remain insert-only.
enum BackupSecretsImporter {

    struct Result {
        var unreadable = 0
        var providersRestored = 0
        var providersSkippedExisting = 0
        var providersWithWriteFailures = 0
        var envVarsRestored = 0
        var envVarsSkippedExisting = 0
        var mcpOAuthRestored = 0
        var mcpOAuthSkippedExisting = 0

        var total: Int { providersRestored + envVarsRestored + mcpOAuthRestored }
    }

    /// [T-envvar-backup-values] Write environment variable VALUES from a
    /// package's secrets.json, never overwriting a value already present.
    ///
    /// Called from the Environment Variables category itself, BEFORE it
    /// creates the variables. The values used to be applied only by the
    /// Providers category's credential pass, so restoring Environment
    /// Variables without Providers (or a package that has only that category,
    /// e.g. from the Android export) created every variable with an EMPTY
    /// value. With both categories selected it worked only because Providers
    /// happens to run first. Running it twice is harmless: the second pass
    /// finds the values present and keeps them.
    @MainActor
    @discardableResult
    static func restoreEnvVarValues(from root: URL, allowedNames: Set<String>) -> (restored: Int, kept: Int, unreadable: Int) {
        guard let secrets = read(from: root) else { return (0, 0, 0) }
        let existing = Set(EnvVarStore.shared.entries.map(\.key))
        return restoreEnvVarValues(secrets.envVars.filter {
            allowedNames.contains($0.name) && !existing.contains($0.name)
        })
    }

    @MainActor
    private static func restoreEnvVarValues(_ envVars: [BackupSecrets.EnvVarSecret]) -> (restored: Int, kept: Int, unreadable: Int) {
        var restored = 0, kept = 0, unreadable = 0
        for e in envVars {
            guard let value = decode(e.value) else { unreadable += 1; continue }
            switch EnvVarStore.restoreValue(value, forKey: e.name) {
            case .saved: restored += 1
            case .existing: kept += 1
            case .failed: unreadable += 1
            }
        }
        return (restored, kept, unreadable)
    }

    /// Read `secrets.json` from an unpacked package root and apply it.
    ///
    /// Returns nil when the package carries no credential section at all —
    /// which is the normal case for a "share copy" export (§3.3).
    @MainActor
    static func read(from root: URL) -> BackupSecrets? {
        let url = root.appendingPathComponent("secrets.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let secrets = try? JSONDecoder().decode(BackupSecrets.self, from: data) else {
            logger.error("[Restore] secrets.json present but unreadable — credentials NOT restored")
            return nil
        }
        return secrets
    }

    /// New packages keep free-form provider fields in the encrypted section.
    /// Legacy packages have no such field and retain their original config.
    @MainActor
    static func providerConfig(from root: URL, publicConfig: ProviderConfig) throws -> ProviderConfig {
        guard let encoded = read(from: root)?.providerConfig else { return publicConfig }
        guard let data = Data(base64Encoded: encoded) else {
            throw BackupError.writeFailed("Invalid provider credentials", underlying: nil)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let original = try decoder.decode(ProviderConfig.self, from: data)
        guard try BackupCredentialScope.providerData(BackupCredentialScope.redactedProviderConfig(original))
                == BackupCredentialScope.providerData(publicConfig) else {
            throw BackupError.writeFailed("Provider credentials do not match this backup", underlying: nil)
        }
        return original
    }

    @MainActor
    static func mcpConfig(from root: URL, publicConfig: [String: Any]) throws -> [String: Any] {
        guard let encoded = read(from: root)?.mcpConfig else { return publicConfig }
        guard let data = Data(base64Encoded: encoded),
              let original = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              try BackupCredentialScope.canonicalJSON(BackupCredentialScope.redactedMCP(original))
                == BackupCredentialScope.canonicalJSON(publicConfig) else {
            throw BackupError.writeFailed("MCP credentials do not match this backup", underlying: nil)
        }
        return original
    }

    /// Restore only credentials belonging to the selected provider records.
    @MainActor
    static func restoreProviders(from root: URL, instanceIds: Set<String>) -> Result? {
        guard let secrets = read(from: root) else { return nil }

        var result = Result()

        for p in secrets.providers where instanceIds.contains(p.instanceId) {
            var wrote = false
            var kept = false
            var writeFailed = false
            // Validate the structured token before its companion metadata.
            let fields: [(String, String?)] = [
                ("api-key", p.apiKey), ("manual-oauth-token", p.manualOAuthToken),
                ("oauth-token", p.oauthToken),
                ("oauth-email", p.oauthEmail), ("oauth-gcp-project", p.oauthGcpProject),
                ("oauth-base-url", p.oauthBaseURL)
            ]
            var validated: [(account: String, data: Data)] = []
            for (account, encoded) in fields {
                guard let encoded else { continue }
                guard let data = Data(base64Encoded: encoded), !data.isEmpty else {
                    writeFailed = true
                    if account == "oauth-token" { break }
                    continue
                }
                let valid = account == "oauth-token"
                    ? ProviderKeychainHelper.validRecoveryToken(data, providerType: p.providerType)
                    : String(data: data, encoding: .utf8) != nil
                guard valid else {
                    writeFailed = true
                    if account == "oauth-token" { break }
                    continue
                }
                validated.append((account, data))
            }
            for outcome in ProviderKeychainHelper.restoreBackupCredentials(validated, instanceId: p.instanceId) {
                switch outcome {
                case .saved: wrote = true
                case .existing: kept = true
                case .failed: writeFailed = true
                }
            }
            if wrote { result.providersRestored += 1 }
            else if kept { result.providersSkippedExisting += 1 }
            if writeFailed { result.providersWithWriteFailures += 1 }
        }

        return result
    }

    @MainActor
    static func restoreMCP(from root: URL, serverIds: Set<String>) -> Result? {
        guard let secrets = read(from: root) else { return nil }
        var result = Result()
        for m in secrets.mcpOAuth where serverIds.contains(m.serverId) {
            var wrote = false
            for (encoded, isToken) in [(m.token, true), (m.clientSecret, false)] {
                guard let encoded else { continue }
                guard let data = Data(base64Encoded: encoded), !data.isEmpty,
                      isToken ? (try? JSONDecoder().decode(MCPOAuthController.StoredTokens.self, from: data)) != nil
                              : String(data: data, encoding: .utf8) != nil else {
                    result.unreadable += 1
                    continue
                }
                switch MCPOAuthController.restoreCredential(data, server: m.serverId, isToken: isToken) {
                case .saved: wrote = true
                case .existing: result.mcpOAuthSkippedExisting += 1
                case .failed: result.unreadable += 1
                }
            }
            if wrote { result.mcpOAuthRestored += 1 }
        }

        return result
    }

    private static func decode(_ b64: String) -> String? {
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
