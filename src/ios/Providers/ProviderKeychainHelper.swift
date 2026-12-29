import CryptoKit
import Foundation
import Security
import UIKit
import os.log

/// Update an existing item in place. A failed write leaves the old item intact.
enum KeychainCredentialWrite {
    /// Only a positive not-found result permits a legacy cloud value to
    /// initialize a credential. Locked or unreadable items remain untouched.
    static func isAbsent(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound
    }

    private static func suppressionKey(service: String, account: String) -> String {
        "legacyCredentialSuppressed.\(service).\(account)"
    }
    static func suppressLegacyImport(service: String, account: String) {
        UserDefaults.standard.set(true, forKey: suppressionKey(service: service, account: account))
    }
    static func isLegacyImportSuppressed(service: String, account: String) -> Bool {
        UserDefaults.standard.bool(forKey: suppressionKey(service: service, account: account))
    }
    static func mayImportLegacy(service: String, account: String) -> Bool {
        !isLegacyImportSuppressed(service: service, account: account)
            && isAbsent(service: service, account: account)
    }

    enum Insertion { case saved, existing, failed }

    /// Insert-only recovery. An item appearing between the lookup and
    /// insertion also wins over the incoming value.
    static func insertForRecovery(_ data: Data, service: String, account: String,
                                  synchronizable: Bool, didInsert: () -> Void = {}) -> Insertion {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true
        ]
        var found: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &found) {
        case errSecSuccess: return .existing
        case errSecItemNotFound: break
        default: return .failed
        }
        query[kSecAttrSynchronizable as String] = synchronizable
        var item = query
        item.removeValue(forKey: kSecReturnData as String)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { return .existing }
        guard status == errSecSuccess else { return .failed }
        // Verification may fail after a real mutation. The generation owner
        // must still invalidate any login that began before the add.
        didInsert()
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              (found as? Data) == data else { return .failed }
        return .saved
    }

    static func save(_ data: Data, matching query: [String: Any], accessible: CFString) -> OSStatus {
        let changes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessible
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        }
        return added
    }
}

// MARK: - Keychain Helper

enum ProviderKeychainHelper {
    private static let account = "api-key"

    /// UserDefaults key for the local "last saved at" timestamp of an API key.
    /// Used for iCloud sync LWW: when a newer device uploads a rotated key, receiving
    /// devices compare `remote.updatedAt` against this stamp to decide whether to
    /// overwrite the local Keychain entry.
    private static func apiKeySavedAtUDKey(instanceId: String) -> String {
        "providerKey.savedAt.\(instanceId)"
    }

    /// Timestamp of the last local save for this instance's API key, or
    /// `.distantPast` if never stamped (legacy entries written before this field existed).
    static func apiKeySavedAt(instanceId: String) -> Date {
        let ud = UserDefaults.standard
        if let ts = ud.object(forKey: apiKeySavedAtUDKey(instanceId: instanceId)) as? Date {
            return ts
        }
        return .distantPast
    }

    /// Stamp the "saved at" time for this instance's API key. Called automatically by
    /// `saveAPIKey`; exposed for the iCloud import path to record when a remote update
    /// won and was applied locally.
    static func stampAPIKeySavedAt(_ date: Date, instanceId: String) {
        UserDefaults.standard.set(date, forKey: apiKeySavedAtUDKey(instanceId: instanceId))
    }

    static func restoreCredential(_ data: Data, instanceId: String,
                                  account: String) -> KeychainCredentialWrite.Insertion {
        if account == "oauth-token", !validRecoveryToken(data, providerType: nil) { return .failed }
        var result = KeychainCredentialWrite.Insertion.failed
        OAuthCredentialState.shared.change(oauthInstanceIds(instanceId, account: account)) {
            var changed = false
            result = KeychainCredentialWrite.insertForRecovery(data,
                service: "com.psyche.app.provider.\(instanceId)", account: account, synchronizable: true) {
                    changed = true
                }
            if case .saved = result {
                if account == "api-key" { stampAPIKeySavedAt(Date(), instanceId: instanceId) }
                if account == "oauth-token" { clearOAuthNeedsReauth(instanceId: instanceId) }
            }
            if changed { notifyAuthChanged(instanceId: instanceId) }
            return changed
        }
        return result
    }

    static func validRecoveryToken(_ data: Data, providerType: String?) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        // Copilot stores a permanent GitHub token. Its session token alone
        // cannot be renewed. Old packages may omit providerType.
        if providerType == "githubCopilot" || (providerType == nil && json["githubToken"] != nil) {
            guard let token = try? JSONDecoder().decode(CopilotTokenStorage.self, from: data) else { return false }
            return !token.githubToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return ["access_token", "accessToken", "refresh_token", "refreshToken"].contains {
            guard let value = json[$0] as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// B01 applies only to an explicit package restore. Sync and migration
    /// continue to use the insert-only restoreCredential above.
    static func restoreBackupCredentials(
        _ fields: [(account: String, data: Data)], instanceId: String
    ) -> [KeychainCredentialWrite.Insertion] {
        var results: [KeychainCredentialWrite.Insertion] = []
        OAuthCredentialState.shared.change([instanceId]) {
            // A manual bearer masks the mark and a new token clears it.
            // Decide for the entire login before changing either item.
            let needsReauth = oauthNeedsReauth(instanceId: instanceId)
            var changed = false
            var skipMetadata = false
            for (account, data) in fields {
                let replace: Bool
                switch account {
                case "api-key", "manual-oauth-token": replace = true
                case "oauth-token": replace = needsReauth
                case "oauth-email", "oauth-gcp-project", "oauth-base-url":
                    guard !skipMetadata else { continue }
                    replace = needsReauth
                default:
                    results.append(.failed)
                    continue
                }
                let result = restoreBackupValue(data, instanceId: instanceId, account: account,
                                                replace: replace, changed: &changed)
                results.append(result)
                // A retained login must not pick up routing data from a
                // different backup account, even if a local field is absent.
                if account == "oauth-token" { skipMetadata = result != .saved }
                guard case .saved = result else { continue }
                if account == "api-key" { stampAPIKeySavedAt(Date(), instanceId: instanceId) }
                if account == "oauth-token" { clearOAuthNeedsReauth(instanceId: instanceId) }
            }
            if changed { notifyAuthChanged(instanceId: instanceId) }
            return changed
        }
        return results
    }

    /// Match the sync-first read order. Only update the item we could read,
    /// never turn an unreadable or concurrently deleted item into an upsert.
    private static func restoreBackupValue(
        _ data: Data, instanceId: String, account: String, replace: Bool, changed: inout Bool
    ) -> KeychainCredentialWrite.Insertion {
        let service = "com.psyche.app.provider.\(instanceId)"
        var existing: [String: Any]?
        if replace || account == "oauth-token" {
            for sync in [true, false] {
                var query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                    kSecAttrSynchronizable as String: sync,
                    kSecReturnData as String: true
                ]
                var found: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &found)
                if status == errSecItemNotFound { continue }
                guard status == errSecSuccess, let local = found as? Data else { return .failed }
                guard replace, local != data else { return .existing }
                query.removeValue(forKey: kSecReturnData as String)
                existing = query
                break
            }
        }
        // Clear old routing before exposing another account's token. If the
        // token write itself fails, put back only the items we removed.
        var removed: [[String: Any]] = []
        var mutated = false
        defer {
            if mutated {
                changed = true
                if account == "oauth-token" {
                    for key in recoveryMetadataAccounts {
                        KeychainCredentialWrite.suppressLegacyImport(service: service, account: key)
                    }
                }
            } else {
                for item in removed {
                    // Insert-only: never replace a concurrent Keychain edit.
                    if SecItemAdd(item as CFDictionary, nil) != errSecSuccess { changed = true }
                }
            }
        }
        if account == "oauth-token" {
            guard detachRecoveryMetadata(service: service, removed: &removed) else { return .failed }
        }
        if let existing {
            let changes = [kSecValueData as String: data]
            guard SecItemUpdate(existing as CFDictionary, changes as CFDictionary) == errSecSuccess
                else { return .failed }
            mutated = true
            return .saved
        }
        return KeychainCredentialWrite.insertForRecovery(
            data, service: service, account: account, synchronizable: true) { mutated = true }
    }

    private static let recoveryMetadataAccounts = ["oauth-email", "oauth-gcp-project", "oauth-base-url"]

    private static func detachRecoveryMetadata(service: String, removed: inout [[String: Any]]) -> Bool {
        for account in recoveryMetadataAccounts {
            for sync in [true, false] {
                var query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                    kSecAttrSynchronizable as String: sync,
                    kSecReturnData as String: true
                ]
                var item: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                if status == errSecItemNotFound { continue }
                guard status == errSecSuccess, let bytes = item as? Data else { return false }
                query.removeValue(forKey: kSecReturnData as String)
                guard SecItemDelete(query as CFDictionary) == errSecSuccess else { return false }
                query[kSecValueData as String] = bytes
                query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                removed.append(query)
            }
        }
        return true
    }

    /// Add the synchronizable item before removing a legacy item, and update an
    /// existing synchronizable item in place. A failed Keychain operation leaves
    /// the previously saved credential untouched.
    @discardableResult
    private static func storeSynchronizableCredentialData(
        _ data: Data,
        service: String,
        account: String,
        instanceId: String,
        kind: String,
        caller: String
    ) -> Bool {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var syncQuery = baseQuery
        syncQuery[kSecAttrSynchronizable as String] = true
        let attributes: [String: Any] = [kSecValueData as String: data]

        let updateStatus = SecItemUpdate(syncQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            removeLegacyCredentialItem(baseQuery, instanceId: instanceId, kind: kind, caller: caller)
            return true
        }
        guard updateStatus == errSecItemNotFound else {
            AppLogger(category: "Keychain").error("update \(kind) instanceId=\(instanceId.prefix(8)) status=\(updateStatus) caller=\(caller)")
            return false
        }

        var addQuery = syncQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            // Another writer may have installed the synchronizable item after
            // the initial lookup. Update that item and keep any legacy copy
            // until the new credential has definitely been written.
            let retryStatus = SecItemUpdate(syncQuery as CFDictionary, attributes as CFDictionary)
            if retryStatus == errSecItemNotFound {
                // A legacy non-synchronizable item may share the same service
                // and account and prevent adding its synchronized counterpart.
                // Keep that item and update its value in place rather than
                // deleting it before a replacement is known to be durable.
                var legacyQuery = baseQuery
                legacyQuery[kSecAttrSynchronizable as String] = false
                let legacyStatus = SecItemUpdate(legacyQuery as CFDictionary, attributes as CFDictionary)
                guard legacyStatus == errSecSuccess else {
                    AppLogger(category: "Keychain").error("update legacy \(kind) instanceId=\(instanceId.prefix(8)) status=\(legacyStatus) caller=\(caller)")
                    return false
                }
                AppLogger(category: "Keychain").warning("kept legacy non-synchronizable \(kind) instanceId=\(instanceId.prefix(8)) because synchronized add returned duplicate caller=\(caller)")
                return true
            }
            guard retryStatus == errSecSuccess else {
                AppLogger(category: "Keychain").error("update \(kind) instanceId=\(instanceId.prefix(8)) retryStatus=\(retryStatus) caller=\(caller)")
                return false
            }
        } else if addStatus != errSecSuccess {
            AppLogger(category: "Keychain").error("add \(kind) instanceId=\(instanceId.prefix(8)) status=\(addStatus) caller=\(caller)")
            return false
        }

        removeLegacyCredentialItem(baseQuery, instanceId: instanceId, kind: kind, caller: caller)
        return true
    }

    private static func removeLegacyCredentialItem(
        _ query: [String: Any], instanceId: String, kind: String, caller: String
    ) {
        var legacyQuery = query
        legacyQuery[kSecAttrSynchronizable as String] = false
        let status = SecItemDelete(legacyQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            AppLogger(category: "Keychain").warning("remove legacy \(kind) instanceId=\(instanceId.prefix(8)) status=\(status) caller=\(caller)")
            return
        }
    }

    @discardableResult
    static func saveAPIKey(_ key: String, instanceId: String, caller: String = #function) -> Bool {
        let service = "com.psyche.app.provider.\(instanceId)"
        guard storeSynchronizableCredentialData(Data(key.utf8), service: service, account: account,
                                                instanceId: instanceId, kind: "apiKey", caller: caller) else {
            return false
        }
        // Stamp the local save time for iCloud LWW conflict resolution.
        stampAPIKeySavedAt(Date(), instanceId: instanceId)
        AppLogger(category: "Keychain").info("write apiKey instanceId=\(instanceId.prefix(8)) keyLen=\(key.count) caller=\(caller)")
        // Refresh credential-derived UI (provider list "configured" dot, etc).
        notifyAuthChanged(instanceId: instanceId)
        return true
    }

    static func loadAPIKey(instanceId: String, caller: String = #function) -> String? {
        let service = "com.psyche.app.provider.\(instanceId)"
        // Try synchronizable first, then fallback to legacy
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let syncStatus = SecItemCopyMatching(syncQuery as CFDictionary, &result)
        if syncStatus == errSecSuccess, let data = result as? Data {
            let s = String(data: data, encoding: .utf8)
            // The successful fast path is deliberately
            // SILENT. It reports that nothing happened — the key was found where
            // it was expected — and it is by far the most frequent Keychain
            // operation in the app: 206 of 260 sampled apiKey reads were this
            // line, including bursts of 40 in a single second from one caller
            // re-reading the same ten instances four times over.
            //
            // Everything with diagnostic value is still logged: writes, deletes,
            // misses (with both OSStatus values) and — importantly — a hit on
            // the LEGACY path, which is the one that says an entry has not yet
            // migrated to the synchronizable form. These were added as temporary
            // scaffolding for T-apikey (3ca9b95ec, 2026-05-08), the bug they
            // were tracking was fixed in 6e7665512, and the scaffolding then
            // stayed for four months.
            //
            // A decode failure is NOT silent: `hit=false` on a successful
            // SecItemCopyMatching means the bytes were not valid UTF-8, which is
            // corruption rather than absence.
            if s == nil {
                AppLogger(category: "Keychain").error("read apiKey instanceId=\(instanceId.prefix(8)) src=sync FOUND BUT NOT UTF-8 bytes=\(data.count) caller=\(caller)")
            }
            return s
        }
        // Fallback to legacy non-sync entry
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        result = nil
        let legacyStatus = SecItemCopyMatching(legacyQuery as CFDictionary, &result)
        guard legacyStatus == errSecSuccess, let data = result as? Data else {
            AppLogger(category: "Keychain").info("read apiKey instanceId=\(instanceId.prefix(8)) hit=false syncStatus=\(syncStatus) legacyStatus=\(legacyStatus) caller=\(caller)")
            return nil
        }
        let s = String(data: data, encoding: .utf8)
        AppLogger(category: "Keychain").info("read apiKey instanceId=\(instanceId.prefix(8)) src=legacy hit=\(s != nil) keyLen=\(s?.count ?? 0) syncStatus=\(syncStatus) caller=\(caller)")
        return s
    }

    static func deleteAPIKey(instanceId: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        KeychainCredentialWrite.suppressLegacyImport(service: service, account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let s1 = SecItemDelete(query as CFDictionary)
        var syncQuery = query
        syncQuery[kSecAttrSynchronizable as String] = true
        let s2 = SecItemDelete(syncQuery as CFDictionary)
        // Clear the LWW stamp so any subsequent import (e.g. rebinding from another
        // device) isn't blocked by a stale "local is newer" comparison.
        UserDefaults.standard.removeObject(forKey: apiKeySavedAtUDKey(instanceId: instanceId))
        AppLogger(category: "Keychain").info("delete apiKey instanceId=\(instanceId.prefix(8)) legacyStatus=\(s1) syncStatus=\(s2) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    // MARK: - OAuth Token (per-instance)

    /// Called at the end of every credential write/delete. Bumps `authRevision`
    /// (invalidates the L1 resolveCurrentEntry cache) and drops this instance's
    /// L2 credential cache entry so the next `hasAnyCredential` re-reads Keychain.
    /// [T-new-session-hang-credential-cache]
    private static func notifyAuthChanged(instanceId: String) {
        ProviderCredentialCache.shared.invalidate(instanceId)
        Task { @MainActor in ProviderConfigStore.shared.authRevision &+= 1 }
    }

    /// Raw-bytes accessors for the structured
    /// OAuth blob.
    ///
    /// The backup importer has the token as opaque JSON straight out of the
    /// package and must not have to switch on every provider type to re-type it
    /// (which would also silently drop any provider type added later). These
    /// read/write the exact same Keychain item as the typed
    /// `saveOAuthToken`/`loadOAuthToken` pair.
    @discardableResult
    static func saveRawOAuthToken(_ data: Data, instanceId: String, caller: String = #function) -> Bool {
        OAuthCredentialState.shared.change([instanceId]) {
            storeOAuthData(data, instanceId: instanceId, caller: caller)
        }
    }

    static func loadRawOAuthToken(instanceId: String) -> Data? {
        oauthData(instanceId: instanceId, caller: #function)
    }

    @discardableResult
    static func saveOAuthToken<T: Codable>(_ token: T, instanceId: String, caller: String = #function) -> Bool {
        guard let data = try? JSONEncoder().encode(token) else {
            AppLogger(category: "Keychain").warning("write oauthToken instanceId=\(instanceId.prefix(8)) ENCODE FAILED caller=\(caller)")
            return false
        }
        return saveRawOAuthToken(data, instanceId: instanceId, caller: caller)
    }

    /// Interactive login is conditional. An import or a logout while the
    /// browser was open must win even if the new token has identical bytes.
    @discardableResult
    static func saveOAuthToken<T: Codable>(
        _ token: T, for login: OAuthCredentialState.Login, resetMetadata: Bool = false,
        caller: String = #function
    ) throws -> OAuthRefreshIdentity {
        let data = try JSONEncoder().encode(token)
        return try OAuthCredentialState.shared.commitLogin(login, data: data) {
            guard storeOAuthData(data, instanceId: login.instanceId, caller: caller) else { return false }
            if resetMetadata { clearOAuthMetadata(instanceId: login.instanceId) }
            return true
        }
    }

    static func saveOAuthMetadata(
        for identity: OAuthRefreshIdentity, email: String? = nil, project: String? = nil, baseURL: String? = nil
    ) throws {
        try identity.saveMetadata(read: { loadRawOAuthToken(instanceId: $0) }) {
            let id = identity.instanceId
            if let email, !saveOAuthString(email, instanceId: id, account: "oauth-email") { return false }
            if let project, !saveOAuthString(project, instanceId: id, account: "oauth-gcp-project") { return false }
            if let baseURL, !saveOAuthString(baseURL, instanceId: id, account: "oauth-base-url") {
                // Undo only this discovery's project, while the identity is still locked.
                if project != nil {
                    deleteOAuthString(instanceId: id, account: "oauth-gcp-project")
                }
                return false
            }
            return true
        }
    }

    // These keys are metadata only. Their writers do not acquire the
    // credential lock or advance the generation of the enclosing operation.
    @discardableResult
    private static func clearOAuthMetadata(instanceId: String) -> Bool {
        var cleared = true
        for account in ["oauth-email", "oauth-gcp-project", "oauth-base-url"] {
            if !deleteOAuthString(instanceId: instanceId, account: account) { cleared = false }
        }
        return cleared
    }

    // Called only while holding the credential lock, either by an external
    // change above or by a validated refresh (which keeps its generation).
    fileprivate static func storeOAuthData(_ data: Data, instanceId: String, caller: String) -> Bool {
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        guard storeSynchronizableCredentialData(data, service: service, account: acct,
                                                instanceId: instanceId, kind: "oauthToken", caller: caller) else {
            return false
        }
        AppLogger(category: "Keychain").info("write oauthToken instanceId=\(instanceId.prefix(8)) blobLen=\(data.count) caller=\(caller)")
        clearOAuthNeedsReauth(instanceId: instanceId)
        notifyAuthChanged(instanceId: instanceId)
        return true
    }

    static func loadOAuthToken<T: Codable>(instanceId: String, as type: T.Type, caller: String = #function) -> T? {
        guard let data = oauthData(instanceId: instanceId, caller: caller) else { return nil }
        guard let decoded = try? JSONDecoder().decode(type, from: data) else {
            AppLogger(category: "Keychain").error("read oauthToken instanceId=\(instanceId.prefix(8)) FOUND BUT UNDECODABLE as \(type) blobLen=\(data.count) caller=\(caller)")
            return nil
        }
        return decoded
    }

    // Raw and typed readers must agree when a legacy item also exists.
    private static func oauthData(instanceId: String, caller: String) -> Data? {
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        // Try synchronizable first
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let syncStatus = SecItemCopyMatching(syncQuery as CFDictionary, &result)
        if syncStatus == errSecSuccess { return result as? Data }
        guard syncStatus == errSecItemNotFound else {
            AppLogger(category: "Keychain").error("read oauthToken instanceId=\(instanceId.prefix(8)) syncStatus=\(syncStatus) caller=\(caller)")
            return nil
        }
        // Fallback to legacy
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        // Clear before reusing: SecItemCopyMatching
        // writes a +1 reference straight through the pointer without releasing
        // what was there, so reusing a non-nil `result` corrupts ARC's
        // ownership bookkeeping (loadAPIKey above already does this).
        result = nil
        let legacyStatus = SecItemCopyMatching(query as CFDictionary, &result)
        guard legacyStatus == errSecSuccess, let data = result as? Data else {
            AppLogger(category: "Keychain").info("read oauthToken instanceId=\(instanceId.prefix(8)) hit=false syncStatus=\(syncStatus) legacyStatus=\(legacyStatus) caller=\(caller)")
            return nil
        }
        AppLogger(category: "Keychain").info("read oauthToken instanceId=\(instanceId.prefix(8)) src=legacy hit=true caller=\(caller)")
        return data
    }

    @discardableResult
    static func deleteOAuthToken(instanceId: String, clearMetadata: Bool = false, caller: String = #function) -> Bool {
        var cleared = false
        OAuthCredentialState.shared.change([instanceId]) {
            cleared = deleteOAuthItem(instanceId: instanceId, account: "oauth-token", caller: caller)
            if clearMetadata, !clearOAuthMetadata(instanceId: instanceId) { cleared = false }
            clearOAuthNeedsReauth(instanceId: instanceId)
            notifyAuthChanged(instanceId: instanceId)
            // Logout invalidates in-flight work even if Keychain cleanup failed.
            return true
        }
        return cleared
    }

    // MARK: - OAuth "needs re-login" mark

    /// Set when the token endpoint rejects a refresh.
    /// Automatic paths never delete an OAuth credential any more (a misread
    /// transient reply used to log users out for good); they call
    /// `markOAuthNeedsReauth` instead, and only an explicit Sign Out or instance
    /// removal deletes the blob.
    ///
    /// The mark is device-local and holds a SHA-256 fingerprint of the rejected
    /// blob, never the credential. It applies only while that exact blob is
    /// still stored, so any new credential lapses it automatically, including
    /// one that arrives through iCloud Keychain from a peer that re-logged in,
    /// where no local save runs to clear it.
    private static func oauthNeedsReauthUDKey(instanceId: String) -> String {
        "oauthNeedsReauthFingerprint.\(instanceId)"
    }

    private static func oauthFingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func markOAuthNeedsReauth(instanceId: String, caller: String = #function) {
        guard let data = loadRawOAuthToken(instanceId: instanceId) else { return }
        let fingerprint = oauthFingerprint(data)
        let key = oauthNeedsReauthUDKey(instanceId: instanceId)
        // [T-oauth-reauth-mark-loop] Marking the credential that is already
        // marked changes nothing, so it must not announce a change. It used
        // to notify every time, and a notification is itself a trigger:
        // authRevision → QuotaStore.credentialsChanged → quota re-check of
        // recently viewed instances → on-demand refresh with the rejected
        // token → rejected again → mark → notify … every ~0.45 s (device log
        // 2026-10-07 19:29:48-19:31:24, instance 37D5CC24: 153 marks). Each
        // round re-rendered every provider row and dropped the row credential
        // cache, so Settings › AI Providers re-read the Keychain on the main
        // thread twice a second while scrolling - the reported stutter - and
        // the app posted the dead refresh token to claude.ai at the same rate.
        if UserDefaults.standard.string(forKey: key) == fingerprint { return }
        UserDefaults.standard.set(fingerprint, forKey: key)
        AppLogger(category: "Keychain").warning("mark oauthNeedsReauth instanceId=\(instanceId.prefix(8)) credentials kept caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    /// True when the stored OAuth credential is the one a refresh rejected
    /// and no manual token (which never refreshes) stands in for it.
    /// Cheap when unmarked (one UserDefaults read, no Keychain access).
    static func oauthNeedsReauth(instanceId: String) -> Bool {
        guard let mark = UserDefaults.standard.string(forKey: oauthNeedsReauthUDKey(instanceId: instanceId)),
              let data = loadRawOAuthToken(instanceId: instanceId),
              oauthFingerprint(data) == mark
        else { return false }
        return loadOAuthString(instanceId: instanceId, account: "manual-oauth-token")?.isEmpty != false
    }

    private static func clearOAuthNeedsReauth(instanceId: String) {
        UserDefaults.standard.removeObject(forKey: oauthNeedsReauthUDKey(instanceId: instanceId))
    }

    // Email, project and routing metadata do not replace a login.
    private static func oauthInstanceIds(_ instanceId: String, account: String) -> [String] {
        account == "oauth-token" || account == "manual-oauth-token" ? [instanceId] : []
    }

    // MARK: - OAuth Strings (per-instance, e.g. email, project ID)

    @discardableResult
    static func saveOAuthString(_ value: String, instanceId: String, account: String, caller: String = #function) -> Bool {
        OAuthCredentialState.shared.change(oauthInstanceIds(instanceId, account: account)) {
            let service = "com.psyche.app.provider.\(instanceId)"
            guard storeSynchronizableCredentialData(Data(value.utf8), service: service, account: account,
                                                    instanceId: instanceId, kind: "oauthString", caller: caller) else {
                return false
            }
            AppLogger(category: "Keychain").info("write oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) valLen=\(value.count) caller=\(caller)")
            notifyAuthChanged(instanceId: instanceId)
            return true
        }
    }

    static func loadOAuthString(instanceId: String, account: String, caller: String = #function) -> String? {
        let service = "com.psyche.app.provider.\(instanceId)"
        // Try synchronizable first
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let syncStatus = SecItemCopyMatching(syncQuery as CFDictionary, &result)
        if syncStatus == errSecSuccess, let data = result as? Data {
            let s = String(data: data, encoding: .utf8)
            // Silent on the successful fast path; a
            // non-UTF-8 payload is still reported.
            if s == nil {
                AppLogger(category: "Keychain").error("read oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) src=sync FOUND BUT NOT UTF-8 bytes=\(data.count) caller=\(caller)")
            }
            return s
        }
        // Fallback to legacy
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        // Clear before reusing — see loadOAuthToken.
        result = nil
        let legacyStatus = SecItemCopyMatching(query as CFDictionary, &result)
        guard legacyStatus == errSecSuccess, let data = result as? Data else {
            AppLogger(category: "Keychain").info("read oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) hit=false syncStatus=\(syncStatus) legacyStatus=\(legacyStatus) caller=\(caller)")
            return nil
        }
        let s = String(data: data, encoding: .utf8)
        AppLogger(category: "Keychain").info("read oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) src=legacy hit=\(s != nil) valLen=\(s?.count ?? 0) syncStatus=\(syncStatus) caller=\(caller)")
        return s
    }

    private static func deleteOAuthItem(instanceId: String, account: String, caller: String) -> Bool {
        let service = "com.psyche.app.provider.\(instanceId)"
        KeychainCredentialWrite.suppressLegacyImport(service: service, account: account)
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let legacy = SecItemDelete(query as CFDictionary)
        query[kSecAttrSynchronizable as String] = true
        let sync = SecItemDelete(query as CFDictionary)
        let cleared = (legacy == errSecSuccess || legacy == errSecItemNotFound) &&
                      (sync == errSecSuccess || sync == errSecItemNotFound)
        let logger = AppLogger(category: "Keychain")
        let result = "delete OAuth instanceId=\(instanceId.prefix(8)) acct=\(account) legacyStatus=\(legacy) syncStatus=\(sync) caller=\(caller)"
        if cleared { logger.info(result) } else { logger.error(result) }
        return cleared
    }

    @discardableResult
    static func deleteOAuthString(instanceId: String, account: String, caller: String = #function) -> Bool {
        var cleared = false
        OAuthCredentialState.shared.change(oauthInstanceIds(instanceId, account: account)) {
            cleared = deleteOAuthItem(instanceId: instanceId, account: account, caller: caller)
            notifyAuthChanged(instanceId: instanceId)
            return true
        }
        return cleared
    }

    static func deleteProviderCredentials(instanceId: String, caller: String = #function) {
        deleteAPIKey(instanceId: instanceId, caller: caller)
        deleteOAuthToken(instanceId: instanceId, clearMetadata: true, caller: caller)
        deleteOAuthString(instanceId: instanceId, account: "manual-oauth-token", caller: caller)
    }
}

extension OAuthRefreshContext {
    static func load(instanceId: String) -> Self? {
        load(
            instanceId: instanceId,
            read: { ProviderKeychainHelper.loadRawOAuthToken(instanceId: $0) },
            write: { id, data in
                ProviderKeychainHelper.storeOAuthData(data, instanceId: id, caller: "OAuth refresh")
            }
        )
    }
}
