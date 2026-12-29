"""Release guards, CoreBluetooth callback isolation and the B01 credential contract."""
import base64
import json
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "src/ios"
RELEASE = ROOT / "scripts/ios-testflight.sh"
B01 = ROOT / "src/shared/backup-restore/b01_restore_scenarios.json"


def source(path):
    return (IOS / path).read_text(encoding="utf-8")


def section(text, start, end):
    first = text.index(start)
    return text[first:text.index(end, first)]


class WebKitReleaseTests(unittest.TestCase):
    def test_public_policy(self):
        code = source("Agent/BrowserUse/BrowserUseManager+Delegates.swift")
        self.assertIn("decisionHandler(.allow, preferences)", code)

    def test_release_check_rejects_both_patterns_before_signing(self):
        subprocess.run(["bash", "-n", RELEASE], check=True)
        script = RELEASE.read_text(encoding="utf-8")
        check = section(script, "python3 -I - <<'WEBKIT'", "\nWEBKIT\n") + "\nWEBKIT\n"
        self.assertLess(script.index(check), script.index("security create-keychain"))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "src/ios/Agent/Policy.swift"
            path.parent.mkdir(parents=True)
            for swift, valid in [
                (source("Agent/BrowserUse/BrowserUseManager+Delegates.swift"), True),
                ("decisionHandler(.allow, preferences)", True),
                ("// WKNavigationActionPolicy.init(rawValue: 3)\nlet policy = .allow", True),
                ("/* .allow.rawValue + 1\n /* inner */ WKNavigationActionPolicy(rawValue: 3) */", True),
                ("WKNavigationActionPolicy(rawValue: 3)", False),
                ("WKNavigationActionPolicy (\n rawValue : value)", False),
                ("WKNavigationActionPolicy.init(rawValue: 3)", False),
                ("WKNavigationActionPolicy /*x*/ . init\n( // y\nrawValue: 3)", False),
                ("let policy = WKNavigationActionPolicy.allow.rawValue + 2", False),
                ("let policy = .allow\n.rawValue+2", False),
                ('let url = "https://test"; let policy = .allow.rawValue + offset', False),
                ("let policy = .allow /* a */ .rawValue + 1", False),
            ]:
                with self.subTest(swift=swift):
                    path.write_text(swift, encoding="utf-8")
                    result = subprocess.run(["bash", "-ec", check], cwd=tmp, text=True,
                                            capture_output=True)
                    self.assertEqual(result.returncode == 0, valid, result.stderr)
                    if not valid:
                        self.assertIn("Policy.swift", result.stderr)


class BluetoothTests(unittest.TestCase):
    """Check both sides of the actual delegate/worker synchronization boundary."""

    @classmethod
    def setUpClass(cls):
        cls.code = source("NativeOffloads/BluetoothOffload.m")
        cls.wait = section(cls.code, "static BLEOperation *waitForCharacteristic(", "static int cmd_read(")
        cls.expire = section(cls.code, "- (void)expireOperation:", "- (void)submitOperationID:")
        cls.submit = section(cls.code, "- (void)submitOperationID:", "- (void)runOperation:")
        cls.start = section(cls.code, "- (void)runOperation:", " didDiscoverServices:")
        cls.finish = section(cls.code, "- (void)finishWithValue:", "@end")

    def test_timeout_cannot_be_success(self):
        self.assertIn("operation.semaphore = dispatch_semaphore_create(0)", self.wait)
        self.assertRegex(self.wait, r"if \(dispatch_semaphore_wait\(operation\.semaphore, [^\n]+ != 0\)"
                         r" \{\s*\[ble expireOperation:operation\];\s*return nil;")
        for action, field, end in [("read", "readValue", "static int cmd_write("),
                                   ("write", "writeSuccess", "// MARK: - notify")]:
            with self.subTest(action=action):
                command = section(self.code, "static int cmd_" + action + "(", end)
                self.assertIn("BLEOperation *operation = waitForCharacteristic(", command)
                self.assertNotIn("ble.semaphore", command)
                self.assertNotIn("usleep", command)
                self.assertNotIn("?: [NSData data]", command)
                failed = section(command, "if (!operation || operation.errorMessage || !operation."
                                 + field + ")", "\n    }")
                self.assertIn(f"Bluetooth {action} timed out.", failed)
                self.assertIn(f'noff_json_error(TOOL_NAME, @"{action}"', failed)
                self.assertIn("return NOFF_EXIT_ERROR;", failed)
                self.assertLess(command.index(failed), command.index("noff_json_envelope("))
        self.assertIn("self.writeSuccess = self.writing && message == nil;", self.finish)
        self.assertIn("!peripheral.canSendWriteWithoutResponse", self.start)

    def test_mismatched_callbacks_cannot_signal(self):
        match = section(self.code, "- (BLEOperation *)pendingForPeripheral:", "- (void)expireOperation:")
        self.assertRegex(match, r"operation.writing == writing && operation.target == characteristic &&\s*"
                         r"\[operation.peripheralID isEqual:peripheral.identifier\] &&\s*"
                         r"\[operation.characteristicID isEqual:characteristic.UUID\]\) \{\s*return operation;")
        self.assertIn("return nil;", match)
        for which, writing, end in [("Update", "NO", "didUpdateNotificationStateForCharacteristic:"),
                                    ("Write", "YES", "@end")]:
            with self.subTest(which=which):
                callback = section(self.code, f"did{which}ValueForCharacteristic:", end)
                self.assertNotIn("dispatch_semaphore_signal", callback)
                self.assertRegex(callback, r"pendingForPeripheral:peripheral characteristic:characteristic "
                                 rf"writing:{writing}\];\s*if \(!operation \|\| !operation.submitted\) return;")
                self.assertLess(callback.index("removeObjectIdenticalTo:operation"),
                                callback.index("[operation finishWithValue:"))
                if which == "Update":
                    self.assertLess(callback.index("if (characteristic.isNotifying) return;"),
                                    callback.index("pendingForPeripheral:"))

    def test_lost_reply_releases_slot_without_disconnect(self):
        self.assertRegex(self.expire, r"@synchronized \(self\) \{\s*operation.expired = YES;")
        self.assertLess(self.expire.index("removeObjectIdenticalTo:operation"),
                        self.expire.index("if (operation.submitted)"))
        self.assertIn("operation.writing ? self.writeRetryAfter : self.readRetryAfter", self.expire)
        for direction in ("read", "write"):
            self.assertIn(f"_{direction}RetryAfter = [NSMapTable weakToStrongObjectsMapTable]", self.code)
        self.assertRegex(self.start, r"@synchronized \(self\) \{\s*if \(operation.expired\) return;")
        busy = section(self.start, "if ([self pendingForPeripheral:", "peripheral.delegate = self")
        self.assertIn("return;", busy)
        self.assertLess(self.start.index(busy), self.start.index("addObject:operation"))
        self.assertIn("systemUptime + kLateReplyWindow", self.expire)
        window = float(re.search(r"kLateReplyWindow = ([\d.]+);", self.code)[1])
        timeout = float(re.search(r"DISPATCH_TIME_NOW, (\d+) \* NSEC_PER_SEC", self.wait)[1])
        self.assertTrue(0 < window < timeout)
        # Both branches must submit without needing another delegate event.
        self.assertIn("doubleValue] - NSProcessInfo.processInfo.systemUptime", self.start)
        self.assertIn("if (delay > 0)", self.start)
        self.assertIn("dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC))", self.start)
        self.assertEqual(self.start.count("[self submitOperationID:operationID"), 2)

    def test_late_callback_and_stale_delayed_submission_are_ignored(self):
        self.assertIn("operation.operationID = ++self.nextOperationID", self.start)
        self.assertIn("uint64_t operationID = operation.operationID", self.start)
        self.assertNotIn("operation.submitted = YES", self.start)
        gate = "if (!operation || operation.operationID != operationID || operation.submitted) return;"
        self.assertLess(self.submit.index(gate), self.submit.index("operation.submitted = YES;"))
        for request in ("readValueForCharacteristic:", "writeValue:"):
            self.assertLess(self.submit.index("operation.submitted = YES;"), self.submit.index(request))
        self.assertRegex(self.finish, r"@synchronized \(self\) \{\s*if \(self.expired\) return;")
        for effect in ["self.readValue =", "self.writeSuccess =", "self.errorMessage =",
                       "dispatch_semaphore_signal(self.semaphore)"]:
            self.assertLess(self.finish.index("if (self.expired) return;"), self.finish.index(effect))
        disconnect = section(self.code, "didDisconnectPeripheral:", "// MARK: CBPeripheralDelegate")
        self.assertIn("removeObjectIdenticalTo:operation", disconnect)


# Replace Security.framework with an in-memory store. Compile the real package
# decoder, importer, recovery writers and OAuth generation lock on Linux.
SWIFT = r'''
import Foundation
typealias CFDictionary = [String: Any]
let kSecClass = "class", kSecClassGenericPassword = "password"
let kSecAttrService = "service", kSecAttrAccount = "account"
let kSecAttrSynchronizable = "sync", kSecAttrSynchronizableAny = "any"
let kSecReturnData = "return", kSecValueData = "data"
let kSecAttrAccessible = "accessible", kSecAttrAccessibleAfterFirstUnlock = "unlocked"
let errSecSuccess = 0, errSecItemNotFound = 1, errSecDuplicateItem = 2
struct AppLogger {
    let category: String
    func error(_ message: String) { fatalError(message) }
}
struct Seed: Decodable {
    var local: [String: String]
    var reauth: Bool
    var legacy: Bool
    var locked: String?
    var failWrite: String?
    var failDelete: String?
    var failReadback: String?
    var insertOnly: String?
}
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let seed = try JSONDecoder().decode(Seed.self, from: Data(contentsOf: root.appendingPathComponent("seed.json")))
var items = seed.local.mapValues { Data($0.utf8) }
var inserted = Set<String>()
var suppressed = Set<String>()
var reauth = seed.reauth
var changes = 0, notifications = 0, stamps = 0
func SecItemCopyMatching(_ query: CFDictionary, _ result: inout AnyObject?) -> Int {
    let account = query[kSecAttrAccount] as! String
    if account == seed.locked { return -1 }
    if account == seed.failReadback && inserted.contains(account) { return -1 }
    let legacy = seed.legacy && !inserted.contains(account)
    if let sync = query[kSecAttrSynchronizable] as? Bool, sync == legacy { return errSecItemNotFound }
    guard let data = items[account] else { return errSecItemNotFound }
    result = data as NSData
    return errSecSuccess
}
func SecItemUpdate(_ query: CFDictionary, _ attrs: CFDictionary) -> Int {
    let account = query[kSecAttrAccount] as! String
    precondition(query[kSecReturnData] == nil && items[account] != nil)
    if account == seed.failWrite { return -1 }
    items[account] = attrs[kSecValueData] as? Data
    changes += 1
    return errSecSuccess
}
func SecItemAdd(_ item: CFDictionary, _ unused: Int?) -> Int {
    let account = item[kSecAttrAccount] as! String
    if items[account] != nil { return errSecDuplicateItem }
    if account == seed.failWrite { return -1 }
    items[account] = item[kSecValueData] as? Data
    inserted.insert(account)
    changes += 1
    return errSecSuccess
}
func SecItemDelete(_ query: CFDictionary) -> Int {
    let account = query[kSecAttrAccount] as! String
    precondition(query[kSecReturnData] == nil)
    if account == seed.failDelete { return -1 }
    guard items.removeValue(forKey: account) != nil else { return errSecItemNotFound }
    return errSecSuccess
}
'''


def swift_fixture():
    keychain = source("Providers/ProviderKeychainHelper.swift")
    importer = source("Agent/Backup/BackupSecretsImporter.swift")
    return (SWIFT
            + section(source("Agent/Backup/BackupSecrets.swift"), "struct BackupSecrets:", "// END BackupSecretsShape")
            + section(source("Providers/Copilot/OAuth/CopilotOAuthManager.swift"), "struct CopilotTokenStorage:",
                      "/// [T-copilot-provider] GitHub Copilot sign-in")
            + "enum KeychainCredentialWrite {\n"
            + section(keychain, "    enum Insertion", "    static func save(")
            + r'''
    static func suppressLegacyImport(service: String, account: String) {
        suppressed.insert(account)
    }
}
enum ProviderKeychainHelper {
    static func oauthNeedsReauth(instanceId: String) -> Bool {
        reauth && items["manual-oauth-token"] == nil
    }
    static func clearOAuthNeedsReauth(instanceId: String) { reauth = false }
    static func notifyAuthChanged(instanceId: String) { notifications += 1 }
    static func stampAPIKeySavedAt(_ date: Date, instanceId: String) { stamps += 1 }
''' + section(keychain, "    static func restoreCredential(", "    /// Add the synchronizable item")
            + section(keychain, "    private static func oauthInstanceIds(", "    // MARK: - OAuth Strings")
            + "}\nprivate let logger = AppLogger(category: \"Backup\")\n"
            + section(importer, "enum BackupSecretsImporter", "    /// [T-envvar-backup-values]")
            + section(importer, "    @MainActor\n    static func read(", "    /// New packages")
            + section(importer, "    @MainActor\n    static func restoreProviders(", "    @MainActor\n    static func restoreMCP(")
            + r'''
}
let state = OAuthCredentialState.shared
let login = state.beginLogin(instanceId: "p")
let report = MainActor.assumeIsolated { () -> BackupSecretsImporter.Result in
    if let token = seed.insertOnly {
        var result = BackupSecretsImporter.Result()
        switch ProviderKeychainHelper.restoreCredential(Data(token.utf8), instanceId: "p", account: "oauth-token") {
        case .saved: result.providersRestored = 1
        case .existing: result.providersSkippedExisting = 1
        case .failed: result.providersWithWriteFailures = 1
        }
        return result
    }
    return BackupSecretsImporter.restoreProviders(from: root, instanceIds: ["p"])!
}
var advanced = false
do {
    _ = try state.commitLogin(login, data: Data()) { false }
} catch is CancellationError {
    advanced = true
} catch OAuthRefreshError.persistenceFailed {
    // The login is still current. Deliberately decline its write.
}
let output: [String: Any] = [
    "items": items.mapValues { String(decoding: $0, as: UTF8.self) },
    "wrote": report.providersRestored, "kept": report.providersSkippedExisting,
    "failures": report.providersWithWriteFailures, "advanced": advanced,
    "changes": changes, "notifications": notifications, "stamps": stamps, "reauth": reauth,
    "suppressed": suppressed.sorted()
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output))
''')


class BackupCredentialTests(unittest.TestCase):
    accounts = {"apiKey": "api-key", "manualOAuthToken": "manual-oauth-token",
                "oauthToken": "oauth-token", "oauthEmail": "oauth-email",
                "oauthGcpProject": "oauth-gcp-project", "oauthBaseURL": "oauth-base-url"}

    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)
        main = cls.root / "main.swift"
        main.write_text(swift_fixture(), encoding="utf-8")
        cls.binary = cls.root / "restore"
        subprocess.run(["swiftc", IOS / "Providers/OAuthRefreshSingleFlight.swift", main,
                        "-o", cls.binary], check=True, timeout=90)

    def restore(self, local, backup, reauth=False, legacy=False, provider=None, **flags):
        seed = dict(local=local, reauth=reauth, legacy=legacy, **flags)
        fields = {k: base64.b64encode(v.encode()).decode() for k, v in backup.items()}
        package = {"providers": [{"instanceId": "p", "providerType": provider, **fields},
                                 {"instanceId": "unselected", "apiKey": "d3Jvbmc="}]}
        for name, payload in [("seed", seed), ("secrets", package)]:
            (self.root / f"{name}.json").write_text(json.dumps(payload), encoding="utf-8")
        return json.loads(subprocess.check_output([self.binary, self.root], timeout=5))

    def test_all_b01_credential_cases(self):
        cases = json.loads(B01.read_text(encoding="utf-8"))["credentials"]["cases"]
        self.assertTrue(cases)
        for case in cases:
            with self.subTest(name=case["name"]):
                account = self.accounts[case["slot"]]
                local = {} if case["local"] is None else {account: case["local"]}
                result = self.restore(local, {case["slot"]: case["backup"]}, case["needsReauth"])
                self.assertEqual(result["items"], {account: case["result"]})
                self.assertEqual(result["failures"], 0)
                for key in ("wrote", "changes", "notifications", "advanced"):
                    self.assertEqual(result[key], case["wrote"], key)
                self.assertEqual(result["kept"], not case["wrote"])
                self.assertEqual(result["stamps"], case["wrote"] and account == "api-key")

    def test_reauth_snapshot_precedes_manual_bearer_and_token(self):
        local = {"oauth-token": '{"accessToken":"old"}', "oauth-email": "old", "oauth-gcp-project": "old"}
        incoming = {"oauthToken": '{"accessToken":"new"}', "oauthEmail": "new",
                    "oauthGcpProject": "new", "manualOAuthToken": "manual"}
        result = self.restore(local, incoming, reauth=True)
        self.assertEqual(result["items"], {self.accounts[k]: v for k, v in incoming.items()})
        self.assertFalse(result["reauth"])
        self.assertTrue(result["advanced"])
        self.assertEqual((result["wrote"], result["kept"], result["failures"]), (1, 0, 0))

    def test_failed_or_invalid_token_does_not_replace_metadata(self):
        local = {"oauth-token": '{"accessToken":"old"}', "oauth-email": "old", "oauth-base-url": "old"}
        valid = '{"accessToken":"new"}'
        for token, flags in [("invalid", {}), ("{}", {}), ("[]", {}), ('{"id":"new"}', {}),
                             ('{"accessToken":"  ","refresh_token":null}', {}), ('{"access_token":123}', {}),
                             ('{"githubToken":"x"}', {"provider": "gemini"}),
                             ('{"sessionToken":"short"}', {"provider": "githubCopilot"}),
                             ('{"githubToken":"  "}', {"provider": "githubCopilot"}),
                             (valid, {"failWrite": "oauth-token"}), (valid, {"locked": "oauth-token"}),
                             (valid, {"failDelete": "oauth-base-url"})]:
            with self.subTest(token=token, flags=flags):
                result = self.restore(local, {"oauthToken": token, "oauthEmail": "new"}, True, **flags)
                self.assertEqual(result["items"], local)
                self.assertTrue(result["reauth"])
                self.assertEqual((result["failures"], result["wrote"], result["advanced"]), (1, 0, False))
                self.assertEqual(result["suppressed"], [])

    def test_replacement_drops_old_metadata_even_when_package_omits_fields(self):
        metadata = {"oauth-email": "old", "oauth-gcp-project": "old", "oauth-base-url": "old"}
        for field in ["accessToken", "refreshToken", "access_token", "refresh_token", "githubToken"]:
            with self.subTest(field=field):
                token = json.dumps({field: "new"})
                local = {"oauth-token": '{"accessToken":"old"}', **metadata}
                result = self.restore(local, {"oauthToken": token, "oauthEmail": "new"}, reauth=True,
                                      provider="githubCopilot" if field == "githubToken" else None)
                self.assertEqual(result["items"], {"oauth-token": token, "oauth-email": "new"})
                self.assertEqual(result["suppressed"], sorted(metadata))
                self.assertEqual((result["wrote"], result["failures"], result["reauth"]), (1, 0, False))
        result = self.restore(metadata, {"oauthToken": '{"accessToken":"fresh"}'})
        self.assertEqual(result["items"], {"oauth-token": '{"accessToken":"fresh"}'})

    def test_kept_login_does_not_inherit_other_accounts_route(self):
        local = {"oauth-token": '{"accessToken":"mine"}', "oauth-email": "mine"}
        result = self.restore(local, {"oauthToken": '{"accessToken":"other"}', "oauthBaseURL": "other"})
        self.assertEqual(result["items"], local)
        self.assertEqual((result["kept"], result["advanced"], result["changes"]), (1, False, 0))

    def test_add_then_failed_verification_still_invalidates_old_login(self):
        token = '{"refreshToken":"new"}'
        for flags in [{}, {"insertOnly": token}]:
            with self.subTest(flags=flags):
                result = self.restore({}, {"oauthToken": token, "oauthEmail": "new"},
                                      failReadback="oauth-token", **flags)
                self.assertEqual(result["items"], {"oauth-token": token})
                self.assertEqual((result["wrote"], result["failures"]), (0, 1))
                self.assertEqual((result["changes"], result["notifications"], result["advanced"]), (1, 1, True))

    def test_failed_add_or_invalid_legacy_token_preserves_generation(self):
        for token, flags in [("{}", {}), ('{"accessToken":"new"}', {"failWrite": "oauth-token"})]:
            result = self.restore({}, {}, insertOnly=token, **flags)
            self.assertEqual(result["items"], {})
            self.assertEqual((result["failures"], result["notifications"], result["advanced"]), (1, 0, False))

    def test_legacy_replacement_and_locked_item(self):
        local = {"api-key": "old"}
        result = self.restore(local, {"apiKey": "new"}, legacy=True)
        self.assertEqual(result["items"], {"api-key": "new"})
        result = self.restore(local, {"apiKey": "new"}, locked="api-key")
        self.assertEqual(result["items"], local)
        self.assertEqual((result["failures"], result["changes"], result["advanced"]), (1, 0, False))


if __name__ == "__main__":
    unittest.main()
