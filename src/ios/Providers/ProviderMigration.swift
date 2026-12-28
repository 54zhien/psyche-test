import Foundation
import Security
import os.log

private let logger = AppLogger(category: "ProviderMigration")

@MainActor
enum ProviderMigration {

    private static let migrationKey = "com.psyche.app.provider-migration-v1-done"
    private static let oauthMigrationKey = "com.psyche.app.provider-migration-oauth-v2-done"

    static func migrateIfNeeded(store: ProviderConfigStore) {
        guard store.canMigrateLegacyProviders else { return }
        if !UserDefaults.standard.bool(forKey: migrationKey) {
            guard migrate(store: store) else {
                logger.warning("Legacy provider configuration incomplete. Will retry on the next launch.")
                return
            }
            UserDefaults.standard.set(true, forKey: migrationKey)
            logger.info("Provider migration complete")
        }

        guard !UserDefaults.standard.bool(forKey: oauthMigrationKey) else { return }
        guard migrateOAuthTokens(store: store) else {
            logger.warning("OAuth migration incomplete. Keeping legacy credentials for retry.")
            return
        }
        UserDefaults.standard.set(true, forKey: oauthMigrationKey)
    }

    // MARK: - V2: Migrate singleton OAuth tokens to per-instance storage

    private static func migrateOAuthTokens(store: ProviderConfigStore) -> Bool {
        let instances = store.instances.filter { $0.credentialType == .oauth && $0.effectiveCustomBaseURL == nil }
        let claude = migrateToken(
            ClaudeOAuthManager.loadLegacyToken(), from: ClaudeOAuthManager.legacyKeychainService,
            account: ClaudeOAuthManager.legacyKeychainAccount,
            to: instances.filter { $0.providerType == .anthropic },
            remove: ClaudeOAuthManager.deleteLegacyToken
        )
        let gemini = migrateToken(
            GeminiOAuthManager.loadLegacyToken(), from: GeminiOAuthManager.legacyKeychainService,
            account: GeminiOAuthManager.legacyKeychainAccount,
            to: instances.filter { $0.providerType == .gemini },
            remove: GeminiOAuthManager.deleteLegacyToken
        )
        let codex = migrateToken(
            CodexOAuthManager.loadLegacyToken(), from: CodexOAuthManager.legacyKeychainService,
            account: CodexOAuthManager.legacyKeychainAccount,
            to: instances.filter { $0.providerType == .openAI },
            remove: CodexOAuthManager.deleteLegacyToken
        )
        return claude && gemini && codex
    }

    /// One legacy token belongs to at most one instance. The recovery writer
    /// inserts only into an empty slot and verifies the bytes before returning.
    private static func migrateToken<Token: Codable>(
        _ token: Token?, from service: String, account: String,
        to instances: [ProviderInstance], remove: @MainActor () -> Void
    ) -> Bool {
        guard let token else {
            // A locked or undecodable source must remain eligible for retry.
            return KeychainCredentialWrite.isAbsent(service: service, account: account)
        }
        guard !instances.isEmpty else { return false }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(token) else { return false }

        // Search for a previous partial migration before using any empty slot.
        // Instances can be reordered between attempts.
        var empty: ProviderInstance?
        var match: ProviderInstance?
        for instance in instances {
            let target = "com.psyche.app.provider.\(instance.id)"
            guard !KeychainCredentialWrite.isLegacyImportSuppressed(service: target, account: "oauth-token") else {
                continue
            }
            if let current = ProviderKeychainHelper.loadRawOAuthToken(instanceId: instance.id) {
                guard let saved = try? JSONDecoder().decode(Token.self, from: current),
                      (try? encoder.encode(saved)) == data else { continue }
                match = instance
                break
            }
            guard KeychainCredentialWrite.isAbsent(service: target, account: "oauth-token") else { return false }
            if empty == nil { empty = instance }
        }

        // All slots may already belong to other accounts or have been signed out.
        guard let instance = match ?? empty else { return true }
        if match == nil {
            guard case .saved = ProviderKeychainHelper.restoreCredential(
                data, instanceId: instance.id, account: "oauth-token"
            ) else { return false }
        }
        if instance.providerType == .gemini, !migrateGeminiMetadata(instanceId: instance.id) {
            return false
        }
        remove()
        return KeychainCredentialWrite.isAbsent(service: service, account: account)
    }

    private static func migrateGeminiMetadata(instanceId: String) -> Bool {
        let keys = [(GeminiOAuthManager.legacyEmailKey, "oauth-email"),
                    (GeminiOAuthManager.legacyProjectIDKey, "oauth-gcp-project")]
        let defaults = UserDefaults.standard
        let service = "com.psyche.app.provider.\(instanceId)"
        for (key, account) in keys {
            guard let value = defaults.string(forKey: key),
                  !KeychainCredentialWrite.isLegacyImportSuppressed(service: service, account: account) else { continue }
            switch ProviderKeychainHelper.restoreCredential(Data(value.utf8), instanceId: instanceId, account: account) {
            case .failed:
                return false
            case .existing:
                guard let saved = ProviderKeychainHelper.loadOAuthString(instanceId: instanceId, account: account) else {
                    return false
                }
                guard saved == value else { continue }
            case .saved:
                break
            }
            defaults.removeObject(forKey: key)
        }
        return true
    }

    // MARK: - V1: Legacy migration

    private static func migrate(store: ProviderConfigStore) -> Bool {
        var config = store.config
        var keys: [(id: String, value: String)] = []
        var destinations = Set<String>()

        // Reuse only the default endpoint. A user-configured relay must never
        // inherit credentials from an unrelated, older account.
        func destination(_ type: ProviderType, _ credential: ProviderCredential,
                         label: String, models: [LLMModel]) -> ProviderInstance {
            if let existing = config.instances.first(where: {
                $0.providerType == type && $0.credentialType == credential
                    && $0.effectiveCustomBaseURL == nil && $0.label == label
            }) {
                return existing
            }
            let instance = ProviderInstance(label: label, providerType: type, credentialType: credential)
            config.instances.append(instance)
            config.modelEntries += models.map { ModelEntry(providerInstanceId: instance.id, model: $0) }
            return instance
        }

        func prepare(_ type: ProviderType, models: [LLMModel], apiService: String,
                     oauthLabel: String, oauthService: String, oauthAccount: String,
                     hasToken: Bool) -> Bool {
            if let key = readLegacyKeychain(service: apiService) {
                let instance = destination(type, .apiKey, label: "\(type.displayName) API Key", models: models)
                destinations.insert(instance.id)
                keys.append((instance.id, key))
            } else if !KeychainCredentialWrite.isAbsent(service: apiService, account: "api-key") {
                return false
            }

            if hasToken {
                let instance = destination(type, .oauth, label: oauthLabel, models: models)
                destinations.insert(instance.id)
            } else if !KeychainCredentialWrite.isAbsent(service: oauthService, account: oauthAccount) {
                return false
            }
            return true
        }

        guard prepare(.anthropic, models: LLMModel.allAnthropic, apiService: "com.psyche.app.anthropic-api-key",
                      oauthLabel: "Claude OAuth", oauthService: ClaudeOAuthManager.legacyKeychainService,
                      oauthAccount: ClaudeOAuthManager.legacyKeychainAccount, hasToken: ClaudeOAuthManager.loadLegacyToken() != nil),
              prepare(.gemini, models: LLMModel.allGemini, apiService: "com.psyche.app.gemini-api-key",
                      oauthLabel: "Gemini OAuth", oauthService: GeminiOAuthManager.legacyKeychainService,
                      oauthAccount: GeminiOAuthManager.legacyKeychainAccount, hasToken: GeminiOAuthManager.loadLegacyToken() != nil),
              prepare(.openAI, models: LLMModel.allOpenAI, apiService: "com.psyche.app.openai-api-key",
                      oauthLabel: "Codex OAuth", oauthService: CodexOAuthManager.legacyKeychainService,
                      oauthAccount: CodexOAuthManager.legacyKeychainAccount, hasToken: CodexOAuthManager.loadLegacyToken() != nil)
        else { return false }

        // Persist destination IDs before writing credentials. An interrupted
        // migration must retry against those same IDs without losing settings.
        guard !destinations.isEmpty else { return true }
        store.applyConfig(config)
        guard let data = try? Data(contentsOf: store.fileURL),
              let saved = try? JSONDecoder().decode(ProviderConfig.self, from: data),
              destinations.isSubset(of: Set(saved.instances.map(\.id))) else { return false }
        for (id, key) in keys {
            let service = "com.psyche.app.provider.\(id)"
            guard !KeychainCredentialWrite.isLegacyImportSuppressed(service: service, account: "api-key") else { continue }
            if case .failed = ProviderKeychainHelper.restoreCredential(Data(key.utf8), instanceId: id, account: "api-key") {
                return false
            }
        }
        return true
    }

    private static func readLegacyKeychain(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "api-key",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
