import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Legacy credential import

    // Legacy records remain readable for recovery. New writes never export
    // credential values through CloudKit.
    static func importProviderSecrets(secretsJson: String) {
        guard let data = secretsJson.data(using: .utf8),
              let secrets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        for entry in secrets {
            guard let instanceId = entry["instanceId"] as? String,
                  let b64Key = entry["apiKey"] as? String,
                  let keyData = Data(base64Encoded: b64Key),
                  let key = String(data: keyData, encoding: .utf8),
                  !key.isEmpty,
                  KeychainCredentialWrite.mayImportLegacy(service: "com.psyche.app.provider.\(instanceId)", account: "api-key") else { continue }
            _ = ProviderKeychainHelper.restoreCredential(keyData, instanceId: instanceId, account: "api-key")
        }
    }

    /// Import env var values from base64 JSON. Only writes if Keychain doesn't already have the value.
    static func importEnvVarSecrets(secretsJson: String) {
        guard let data = secretsJson.data(using: .utf8),
              let secrets = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else { return }
        for entry in secrets {
            guard let key = entry["key"],
                  let b64Value = entry["value"],
                  let valueData = Data(base64Encoded: b64Value),
                  let value = String(data: valueData, encoding: .utf8),
                  !value.isEmpty else { continue }
            if EnvVarStore.isKeychainValueAbsent(forKey: key) {
                _ = EnvVarStore.insertLegacyValueIfAbsent(value, forKey: key)
            }
        }
    }

}

/// Check the transport configuration separately from the dedicated key fields.
/// Never silently strip a private gateway and redirect a peer to a default API.
enum CloudProviderPrivacy {
    static func canUploadEndpoint(_ raw: String?, userAgent: String?) -> Bool {
        guard userAgent?.isEmpty != false else { return false }
        guard let raw, !raw.isEmpty else { return true }
        guard let url = URLComponents(string: raw),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return false }
        return url.path.range(of: "(?i)(api[-_]?key|token[=/]|bearer|secret[=/]|sk-[a-z0-9_-]{12,})",
                              options: .regularExpression) == nil
    }

    static func canUploadOverrides(_ overrides: ModelOverrides) -> Bool {
        overrides.customHeaders?.isEmpty != false && overrides.extraBodyParams?.isEmpty != false
    }

    static func canUpload(_ config: ProviderConfig) -> Bool {
        config.instances.allSatisfy { canUploadEndpoint($0.customBaseURL, userAgent: $0.customUserAgent) }
            && config.modelEntries.allSatisfy { canUploadOverrides($0.overrides) }
    }
}
