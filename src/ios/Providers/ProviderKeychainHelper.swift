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

    /// Recovery never updates. An item appearing between the lookup and
    /// insertion also wins over the incoming value.
    static func insertForRecovery(_ data: Data, service: String, account: String,
                                  synchronizable: Bool) -> Insertion {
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
        guard status == errSecSuccess, SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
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
        let result = KeychainCredentialWrite.insertForRecovery(data,
            service: "com.psyche.app.provider.\(instanceId)", account: account, synchronizable: true)
        if case .saved = result {
            if account == "api-key" { stampAPIKeySavedAt(Date(), instanceId: instanceId) }
            if account == "oauth-token" { clearOAuthNeedsReauth(instanceId: instanceId) }
            notifyAuthChanged(instanceId: instanceId)
        }
        return result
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
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        guard storeSynchronizableCredentialData(data, service: service, account: acct,
                                                instanceId: instanceId, kind: "rawOAuthToken", caller: caller) else {
            return false
        }
        clearOAuthNeedsReauth(instanceId: instanceId)
        notifyAuthChanged(instanceId: instanceId)
        return true
    }

    static func loadRawOAuthToken(instanceId: String) -> Data? {
        let service = "com.psyche.app.provider.\(instanceId)"
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "oauth-token",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    static func saveOAuthToken<T: Codable>(_ token: T, instanceId: String, caller: String = #function) -> Bool {
        guard let data = try? JSONEncoder().encode(token) else {
            AppLogger(category: "Keychain").warning("write oauthToken instanceId=\(instanceId.prefix(8)) ENCODE FAILED caller=\(caller)")
            return false
        }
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
        if syncStatus == errSecSuccess, let data = result as? Data {
            let decoded = try? JSONDecoder().decode(type, from: data)
            // Silent on the successful fast path, as for
            // apiKey above. A DECODE failure is kept and raised to error: the
            // blob was found but does not fit the expected Codable, which is the
            // shape of a schema change or a corrupted entry — and it presents to
            // the caller as "not signed in", so it needs to be greppable.
            if decoded == nil {
                AppLogger(category: "Keychain").error("read oauthToken instanceId=\(instanceId.prefix(8)) src=sync FOUND BUT UNDECODABLE as \(type) blobLen=\(data.count) caller=\(caller)")
            }
            return decoded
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
        let decoded = try? JSONDecoder().decode(type, from: data)
        AppLogger(category: "Keychain").info("read oauthToken instanceId=\(instanceId.prefix(8)) src=legacy hit=true decoded=\(decoded != nil) syncStatus=\(syncStatus) caller=\(caller)")
        return decoded
    }

    static func deleteOAuthToken(instanceId: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        KeychainCredentialWrite.suppressLegacyImport(service: service, account: acct)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
        ]
        let s1 = SecItemDelete(query as CFDictionary)
        var syncQuery = query
        syncQuery[kSecAttrSynchronizable as String] = true
        let s2 = SecItemDelete(syncQuery as CFDictionary)
        AppLogger(category: "Keychain").info("delete oauthToken instanceId=\(instanceId.prefix(8)) legacyStatus=\(s1) syncStatus=\(s2) caller=\(caller)")
        clearOAuthNeedsReauth(instanceId: instanceId)
        notifyAuthChanged(instanceId: instanceId)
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

    // MARK: - OAuth Strings (per-instance, e.g. email, project ID)

    @discardableResult
    static func saveOAuthString(_ value: String, instanceId: String, account: String, caller: String = #function) -> Bool {
        let service = "com.psyche.app.provider.\(instanceId)"
        guard storeSynchronizableCredentialData(Data(value.utf8), service: service, account: account,
                                                instanceId: instanceId, kind: "oauthString", caller: caller) else {
            return false
        }
        AppLogger(category: "Keychain").info("write oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) valLen=\(value.count) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
        return true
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

    static func deleteOAuthString(instanceId: String, account: String, caller: String = #function) {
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
        AppLogger(category: "Keychain").info("delete oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) legacyStatus=\(s1) syncStatus=\(s2) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    static func deleteProviderCredentials(instanceId: String, caller: String = #function) {
        deleteAPIKey(instanceId: instanceId, caller: caller)
        deleteOAuthToken(instanceId: instanceId, caller: caller)
        deleteOAuthString(instanceId: instanceId, account: "oauth-email", caller: caller)
        deleteOAuthString(instanceId: instanceId, account: "oauth-gcp-project", caller: caller)
        deleteOAuthString(instanceId: instanceId, account: "oauth-base-url", caller: caller)
        deleteOAuthString(instanceId: instanceId, account: "manual-oauth-token", caller: caller)
    }
}
