"""Run the production Swift backup and cookie logic in disposable directories.

Linux uses libcrypto for SHA256 and a test double for AES-GCM and WebKit.
No network, real application support directory or device credentials are used.
"""
import ctypes.util
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path


AGENT = Path(__file__).resolve().parents[2] / "src/ios/Agent"


def source(name):
    return (AGENT / (name + ".swift")).read_text(encoding="utf-8")


def isolated(text):
    text = re.sub(r"FileManager\.default\s*\.urls\(for: \.applicationSupportDirectory,\s*"
                  r"in: \.userDomainMask\)\[0\]", "sandbox", text)
    if ".applicationSupportDirectory" in text:
        raise AssertionError("Test must redirect every Application Support lookup")
    return text


SWIFT = r"""
import Foundation
#if os(Linux)
import FoundationNetworking
import TestLibraries

func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }

// The Linux test toolchain lacks Apple's CryptoKit and Compression modules.
// Bind the system SHA256 implementation for the small fixtures below.
struct SHA256 {
    private var bytes = Data()
    mutating func update(data: Data) { bytes.append(data) }
    func finalize() -> [UInt8] { Self.hash(data: bytes) }
    static func hash(data: Data) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { hashBytes($0.baseAddress, data.count, &digest) }
        return digest
    }
}

// Exercise segment framing, plaintext selection and AAD on Linux. Real
// AES-GCM remains in use on platforms that provide CryptoKit.
struct SymmetricKey { let data: Data }
enum AES {
    enum GCM {
        struct SealedBox {
            let combined: Data?
            init(combined: Data) throws { self.combined = combined }
        }
        static func seal(_ chunk: Data, using: SymmetricKey, authenticating aad: Data) throws -> SealedBox {
            try SealedBox(combined: Data(SHA256.hash(data: aad).prefix(28)) + chunk)
        }
        static func open(_ box: SealedBox, using: SymmetricKey, authenticating aad: Data) throws -> Data {
            guard let data = box.combined, data.starts(with: SHA256.hash(data: aad).prefix(28))
            else { throw CocoaError(.fileReadCorruptFile) }
            return data.dropFirst(28)
        }
    }
}
#else
import CryptoKit
#endif

let fm = FileManager.default
let sandbox = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let scenario = CommandLine.arguments[2]
let inputURL = sandbox.appendingPathComponent("input")
let stage = sandbox.appendingPathComponent(scenario.hasPrefix("blob-") ? scenario : "stage")
struct AppLogger {
    let category: String
    func info(_ s: String) {}
    func error(_ s: String) {}
    func warning(_ s: String) {}
}
private let logger = AppLogger(category: "fixture")
struct BackupRescueIndex {
    static let manifestCopyFilename = "manifest.rescue.json"
    static let filename = "rescue.json"
}
enum BackupCategory: String { case sharedFiles, memory, bots, mcpServers }
enum AIChatViewModel {
    static let psycheSharedPersistentDir = sandbox.appendingPathComponent("shared")
    static let psycheMemoryPersistentDir = sandbox.appendingPathComponent("memory")
}
enum BotDirectoryLayout { static let botsRootURL = sandbox.appendingPathComponent("bots") }
enum MCPStore { static let syncFileURL = sandbox.appendingPathComponent("mcp/data") }
enum ProviderConfigStore { static let configFileURLForBackup = sandbox.appendingPathComponent("provider") }

protocol WKHTTPCookieStoreObserver: AnyObject {
    func cookiesDidChange(in store: WKHTTPCookieStore)
}
@MainActor final class WKHTTPCookieStore {
    var live: [HTTPCookie] = []
    var injected: [String] = []
    var nextRead: CheckedContinuation<Void, Never>?
    weak var observer: WKHTTPCookieStoreObserver?
    func add(_ value: WKHTTPCookieStoreObserver) { observer = value }
    func allCookies() async -> [HTTPCookie] {
        nextRead?.resume()
        nextRead = nil
        return live
    }
    func setCookie(_ cookie: HTTPCookie) async {
        if scenario == "clear-during-set" { CookieBackupStore.shared.forgetAll() }
        if scenario == "clear-window", injected.isEmpty {
            // WebKit has removed the website data but the callback is pending.
            CookieBackupStore.shared.beginClearAll()
            live.removeAll()
        }
        injected.append(cookie.name)
        live.append(cookie)
    }
    func deleteCookie(_ cookie: HTTPCookie) async { live.removeAll { $0 == cookie } }
}
@MainActor final class WKWebsiteDataStore {
    static let shared = WKWebsiteDataStore()
    static func `default`() -> WKWebsiteDataStore { shared }
    let httpCookieStore = WKHTTPCookieStore()
}

func changeSource(_ url: URL, beforeCRC: Bool) throws {
    guard url == inputURL else { return }
    switch (scenario, beforeCRC) {
    case ("rewrite-before-crc", true), ("rewrite", false):
        try Data("changed!".utf8).write(to: url)
    case ("short", false), ("batch-short", false):
        try Data("cut".utf8).write(to: url)
    case ("grow", false):
        try Data("original+".utf8).write(to: url)
    default: break
    }
}

@main struct Runner {
    static func stagedMutation() throws {
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let store = BackupBlobStore(stagingRoot: stage, maxFileBytes: nil)
        let data = scenario == "blob-valid" ? Data(repeating: 37, count: BackupCrypto.segmentSize + 3)
                                            : Data("original".utf8)
        guard case .stored(let sha, let size) = try store.addData(data, logicalPath: "x")
        else { fatalError("missing initial blob") }
        let path = BackupBlobStore.packagePath(for: sha)
        let blob = stage.appendingPathComponent(path)
        let index = sandbox.appendingPathComponent("files.index.jsonl")
        let row = BackupFileIndexEntry.file(path: "x", size: size, sha256: sha, category: .sharedFiles)
        try JSONEncoder().encode(row).write(to: index)
        let resumed = BackupBlobStore(stagingRoot: stage, maxFileBytes: nil)
        let writer = try BackupZipWriter(url: sandbox.appendingPathComponent("result.zip"))
        let edit = Data((scenario.hasSuffix("short") ? "cut" : "changed!").utf8)
        let packager = Packager()
        do {
            if scenario.hasPrefix("blob-resume") { try edit.write(to: blob) }
            try resumed.rehydrate(fromFileIndexAt: index)
            precondition(resumed.blobIndex.count == 1)
            if scenario.hasPrefix("blob-pack") || scenario.hasPrefix("blob-encrypt") {
                try edit.write(to: blob)
            }
            if scenario.hasPrefix("blob-pack-batch") {
                for i in 0..<16 { try data.write(to: stage.appendingPathComponent("item\(i)")) }
            }
            var sealed: [String: String]?
            if scenario.hasPrefix("blob-encrypt") || scenario == "blob-cipher" || scenario == "blob-valid" {
                let keys = BackupCrypto.Keys()
                sealed = try packager.encryptStagedMembers(in: stage, keys: keys)
                let cipher = blob.appendingPathExtension("enc")
                if scenario == "blob-cipher" { try edit.write(to: cipher) }
                if scenario == "blob-valid" {
                    let restored = sandbox.appendingPathComponent("decrypted")
                    try BackupCrypto.decryptFile(at: cipher, to: restored, key: keys.dataKey, path: path + ".enc")
                    let plain = try Data(contentsOf: restored)
                    precondition(plain == data)
                }
            }
            if scenario == "blob-missing" { try fm.removeItem(at: blob) }
            try packager.appendStagedMembers(from: stage, to: writer)
            try resumed.verifyPackagedBlobs(in: writer, encryptedDigests: sealed)
            try writer.close()
            print("success")
        } catch BackupZipWriter.WriteError.sourceChanged {
            if scenario.hasPrefix("blob-resume") { precondition(resumed.blobIndex.isEmpty) }
            if scenario.hasPrefix("blob-encrypt") {
                precondition(!fm.fileExists(atPath: blob.appendingPathExtension("enc").path))
            }
            print("source changed")
        }
    }

    static func archive() throws {
        let original = Data("original".utf8)
        try original.write(to: inputURL)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let writer = try BackupZipWriter(url: sandbox.appendingPathComponent("result.zip"))
        let blobs = BackupBlobStore(stagingRoot: stage, maxFileBytes: nil)
        if scenario == "stage" {
            guard case .stored(let digest, _) = try blobs.addFile(at: inputURL, logicalPath: "x")
            else { fatalError("missing staged file") }
            let copy = stage.appendingPathComponent(BackupBlobStore.packagePath(for: digest))
            try Data("changed!".utf8).write(to: inputURL)
            let stored = try Data(contentsOf: copy)
            precondition(stored == original)
            let hash = try BackupBlobStore.sha256OfFile(at: copy)
            precondition(hash == digest)
            // The ZIP layer receives opaque ciphertext, after encryption.
            try fm.removeItem(at: copy)
            try Data([0, 255, 17, 42, 3]).write(to: copy.appendingPathExtension("enc"))
            for i in 0..<16 {
                try Data([UInt8(i)]).write(to: stage.appendingPathComponent("record\(i).enc"))
            }
            try Packager().appendStagedMembers(from: stage, to: writer)
        } else {
            blobs.packageSink = writer
            do {
                if scenario == "batch-short" {
                    try writer.addFiles((0..<16).map { (source: inputURL, name: "f\($0)") })
                } else {
                    try blobs.addFile(at: inputURL, logicalPath: "x")
                }
            } catch BackupZipWriter.WriteError.sourceChanged {
                if scenario != "batch-short" {
                    precondition(blobs.exportFailure != nil && blobs.blobIndex.isEmpty)
                }
                do {
                    try writer.close()
                    fatalError("finalized a failed ZIP")
                } catch BackupZipWriter.WriteError.sourceChanged {
                    print("source changed")
                    return
                }
            }
            try blobs.addData(Data(), logicalPath: "empty")
        }
        let manifest = try JSONEncoder().encode(["integrity": writer.integrity])
        try writer.addData(manifest, name: "manifest.json")
        try writer.close()
        print("success")
    }

    static func journal() throws {
        typealias Journal = BackupRestoreJournal
        let root = Journal.stagingRoot(runId: "A")
        let live = AIChatViewModel.psycheSharedPersistentDir
        let file = live.appendingPathComponent("lost")
        let provider = ProviderConfigStore.configFileURLForBackup
        if scenario == "cleanup-restart" {
            precondition(Journal.reconcileAtLaunch() == nil)
            precondition(!fm.fileExists(atPath: root.path))
            try Journal.begin(backupId: "B", categories: [])
            Journal.finish(runId: "B")
            return
        }
        if scenario == "cleanup-reconcile" {
            Journal.reconcileAtLaunch()
            fatalError("cleanup fault was not injected")
        }
        if scenario == "unreadable" {
            Journal.reconcileAtLaunch()
            precondition(fm.fileExists(atPath: root.path))
            return
        }
        if scenario == "recover" {
            precondition(Journal.reconcileAtLaunch() != nil)
            try Journal.begin(backupId: "B", categories: [])
            Journal.finish(runId: "B")
            return
        }
        if scenario == "retain" {
            Journal.reconcileAtLaunch()
            do {
                try Journal.begin(backupId: "B", categories: [])
                fatalError("lost a committed snapshot with corrupt metadata")
            } catch { precondition(Journal.interrupted()?.backupId == "A") }
            return
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: live, withIntermediateDirectories: true)
        try Journal.begin(backupId: "A", categories: ["sharedFiles"])
        try Data("before".utf8).write(to: file)
        let name = "sharedFiles-shared"
        if scenario == "mixed" || scenario == "corrupt" || scenario == "cleanup-finish" {
            let saved = try Journal.commitSnapshot(of: live, named: name, in: root)
            try fm.removeItem(at: file)
            if scenario == "cleanup-finish" {
                Journal.finish(runId: "A")
                fatalError("cleanup fault was not injected")
            }
            if scenario == "corrupt" {
                try fm.removeItem(at: saved.deletingLastPathComponent().appendingPathComponent(".live-path"))
                return
            }
            try Data("config".utf8).write(to: provider)
            _ = try Journal.commitSnapshot(of: provider, named: Journal.providerSnapshotName, in: root)
            try fm.removeItem(at: provider)
        }
        // Exit without finish, with a copy in progress or ready but not renamed.
        let pending = root.appendingPathComponent(scenario == "legacy" ? name : ".staging")
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: pending.appendingPathComponent("uncommitted"))
        if scenario == "mixed" {
            try Data(live.path.utf8).write(to: pending.appendingPathComponent(".live-path"))
        }
    }

    @MainActor static func cookies() async throws {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let backup = CookieBackupStore.shared
        func cookie(_ name: String, _ domain: String) -> HTTPCookie {
            HTTPCookie(properties: [.name: name, .value: "token", .path: "/", .domain: domain])!
        }
        let login = cookie("login", "example.com")
        let sibling = cookie("pref", "api.example.com")
        switch scenario {
        case "logout", "manual": store.live = [login, sibling]
        case "warm": store.live = [sibling]
        case "last": store.live = [login]
        default: break
        }
        if scenario != "sync-only" {
            backup.start()
            backup.start()
        }
        await backup.syncIfNeeded()
        if scenario == "logout" || scenario == "last" {
            let path = sandbox.appendingPathComponent("BrowserCookieBackup/example.com.txt")
            let initial = try String(contentsOf: path, encoding: .utf8)
            precondition(initial.contains("login"))
            store.live.removeAll { $0.name == "login" }
            // Wait for the observer's actual read, without a timing assumption.
            await withCheckedContinuation { continuation in
                store.nextRead = continuation
                store.observer?.cookiesDidChange(in: store)
            }
            await backup.syncIfNeeded()
            backup.start()
        } else if scenario == "manual" {
            store.live.removeAll { $0.name == "login" }
            await backup.reconcileDomainAfterUserEdit("example.com")
        } else if scenario == "clear" {
            store.live = []
            backup.forgetAll()
        } else if scenario == "clear-window" {
            precondition(store.injected.count == 1 && store.live.isEmpty)
            // A stale WebKit snapshot during removeData must not reach disk.
            store.live = [login]
            await backup.syncIfNeeded()
            precondition(!fm.fileExists(atPath: sandbox.appendingPathComponent("BrowserCookieBackup/example.com.txt").path))
            store.live = []
            backup.forgetAll()
            await backup.syncIfNeeded()
        }
        print(store.live.map(\.name).sorted().joined(separator: ",") + "|" + store.injected.sorted().joined(separator: ","))
    }

    @MainActor static func main() async throws {
        if scenario.hasPrefix("blob-") { try stagedMutation(); return }
        switch scenario {
        case "cleanup-finish", "cleanup-reconcile", "cleanup-restart", "unreadable": try journal()
        case "pending", "mixed", "recover", "corrupt", "retain", "legacy": try journal()
        case "logout", "last", "cold", "manual", "warm", "clear", "clear-during-set", "sync-only", "clear-window":
            try await cookies()
        default: try archive()
        }
    }
}
"""


def harness_sources(folder):
    writer = source("Backup/BackupZipWriter")
    # Inject deterministic edits between actual production passes, without
    # relying on a racing thread or a sleep to catch a particular file size.
    writer = writer.replace("let size = try Self.fileSize(source)",
                            "try changeSource(source, beforeCRC: true)\n        let size = try Self.fileSize(source)")
    writer = writer.replace("let input = try FileHandle(forReadingFrom: source)",
                            "try changeSource(source, beforeCRC: false)\n        let input = try FileHandle(forReadingFrom: source)")
    blobs = source("Backup/BackupBlobStore").split("// MARK: - [T-backup-scan-jetsam]")[0]
    cookies = isolated(source("BrowserUse/CookieBackupStore")).replace("import WebKit", "")
    journal = isolated(source("Backup/BackupRestoreJournal"))
    # Die partway through deleting a committed snapshot, on either exit path.
    journal = journal.replace("try fm.removeItem(at: root)", """
                if scenario == "cleanup-finish" || scenario == "cleanup-reconcile" {
                    let saved = root.appendingPathComponent("snapshot-sharedFiles-shared")
                    let victim = scenario == "cleanup-finish" ? ".live-path" : "payload"
                    try fm.removeItem(at: saved.appendingPathComponent(victim))
                    exit(0)
                }
                try fm.removeItem(at: root)""")
    exporter = source("Backup/BackupExporter")
    pack = "struct Packager {\n"
    for method in ("appendStagedMembers", "encryptStagedMembers"):
        body = exporter.split("private func " + method, 1)[1].split("\n    }", 1)[0]
        pack += "    func " + method + body + "\n    }\n"
    pack += "}\n"
    fmt = source("Backup/BackupFormat")
    digest = fmt.split("static func isDigest(", 1)[1].split("\n    }", 1)[0]
    pack += "enum BackupRoomArchive { static func isDigest(" + digest + "\n    }\n}\n"
    crypto = source("Backup/BackupCrypto")
    pack += """
enum BackupCrypto {
    enum CryptoError: Error { case corruptMember(String) }
    struct Keys {
        let dataKey = SymmetricKey(data: Data(repeating: 1, count: 32))
        let secretsKey = SymmetricKey(data: Data(repeating: 2, count: 32))
    }
"""
    for name in ("segmentSize", "magic"):
        pack += re.search(r"    static let " + name + r" = .+", crypto)[0] + "\n"
    pack += "    static func encryptFile(" + crypto.split("    static func encryptFile(", 1)[1].split(
        "    // MARK: - Manifest authentication", 1)[0] + "}\n"
    index = fmt.split("struct BackupFileIndexEntry:", 1)[1]
    index = "struct BackupFileIndexEntry:" + index.split("// MARK: - JSONL records", 1)[0]
    flags = []
    if sys.platform.startswith("linux"):
        crypto = ctypes.util.find_library("crypto")
        if not crypto:
            raise unittest.SkipTest("libcrypto required by Linux Swift harness")
        (folder / "module.modulemap").write_text(
            'module TestLibraries [system] { header "test.h" link "z" export * }\n')
        (folder / "test.h").write_text("""
#include <zlib.h>
extern unsigned char *SHA256(const unsigned char *, size_t, unsigned char *);
static inline void hashBytes(const void *bytes, size_t size, unsigned char *digest) {
    SHA256(bytes, size, digest);
}
""")
        flags = ["-I", str(folder), "-Xlinker", "-l:" + crypto]
        writer = writer.replace("import Compression", "").replace("import CryptoKit", "")
        writer = writer.replace("import zlib", "import TestLibraries").replace("zlib.crc32", "TestLibraries.crc32")
        writer = writer.split("    /// Raw deflate", 1)[0] + "    // MARK: - CRC32" + writer.split("// MARK: - CRC32", 1)[1]
        blobs = blobs.replace("import CryptoKit", "")
        cookies = "import FoundationNetworking\n" + cookies
    files = [SWIFT + "\n" + index + "\n" + pack, writer, blobs, cookies, journal]
    for i, code in enumerate(files):
        path = folder / f"fixture{i}.swift"
        path.write_text(code, encoding="utf-8")
        flags.append(str(path))
    return flags


@unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required for Swift integration tests")
class BackupAndCookieSafetyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(build.cleanup)
        folder = Path(build.name)
        cls.binary = folder / "safety"
        subprocess.run(["swiftc", "-parse-as-library", *harness_sources(folder), "-o", cls.binary],
                       check=True, cwd=folder)

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.backup = self.root / "BrowserCookieBackup" / "example.com.txt"

    def run_scenario(self, name):
        result = subprocess.run([self.binary, self.root, name], cwd=self.root,
                                text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_mutations_abort_instead_of_padding_or_finalizing(self):
        for case in ("rewrite-before-crc", "rewrite", "short", "grow", "batch-short"):
            with self.subTest(case=case):
                self.assertEqual(self.run_scenario(case), "source changed")
                path = self.root / "result.zip"
                self.assertFalse(zipfile.is_zipfile(path))
                if "short" in case:
                    self.assertTrue(path.read_bytes().endswith(b"cut"))

    def test_actual_zip_integrity_for_streamed_and_staged_ciphertext(self):
        for case in ("plain", "stage"):
            with self.subTest(case=case):
                self.assertEqual(self.run_scenario(case), "success")
                with zipfile.ZipFile(self.root / "result.zip") as package:
                    self.assertIsNone(package.testzip())
                    integrity = json.loads(package.read("manifest.json"))["integrity"]
                    names = set(package.namelist()) - {"manifest.json"}
                    self.assertEqual(len(names), 2 if case == "plain" else 17)
                    self.assertEqual(integrity, {k: hashlib.sha256(package.read(k)).hexdigest() for k in names})
                    if case == "stage":
                        self.assertTrue(all(k.endswith(".enc") for k in names))
                    else:
                        self.assertTrue(all(k.endswith(h) for k, h in integrity.items()))

    def test_staged_blob_must_match_its_content_address(self):
        for step in ("resume", "pack", "pack-batch", "encrypt"):
            for mutation in ("short", "rewrite"):
                with self.subTest(step=step, mutation=mutation):
                    self.assertEqual(self.run_scenario(f"blob-{step}-{mutation}"), "source changed")
                    self.assertFalse(zipfile.is_zipfile(self.root / "result.zip"))
        self.assertEqual(self.run_scenario("blob-missing"), "source changed")
        self.assertEqual(self.run_scenario("blob-cipher"), "source changed")

    def test_valid_multisegment_blob_uses_the_existing_decryption_format(self):
        self.assertEqual(self.run_scenario("blob-valid"), "success")

    def test_crash_during_cleanup_never_replays_a_partial_snapshot(self):
        for case in ("cleanup-finish", "cleanup-reconcile"):
            with self.subTest(case=case):
                if case == "cleanup-reconcile":
                    self.run_scenario("mixed")
                self.run_scenario(case)
                journal = self.root / "BackupRestore"
                self.assertTrue((journal / "rollback-A").exists())
                self.assertFalse((journal / "in-progress.json").exists())
                self.run_scenario("cleanup-restart")
                self.assertFalse(any(journal.iterdir()))
                self.assertEqual((self.root / "shared/lost").exists(), case == "cleanup-reconcile")

    def test_unreadable_marker_does_not_authorize_snapshot_cleanup(self):
        self.run_scenario("mixed")
        (self.root / "BackupRestore/in-progress.json").write_text("{")
        self.run_scenario("unreadable")

    def test_incomplete_copy_cannot_lock_next_restore(self):
        for case in ("pending", "legacy", "mixed"):
            with self.subTest(case=case):
                self.run_scenario(case)
                self.run_scenario("recover")
                self.assertFalse(any((self.root / "BackupRestore").iterdir()))
                self.assertEqual((self.root / "shared/lost").read_text(), "before")
                self.assertFalse((self.root / "shared/uncommitted").exists())
                if case == "mixed":
                    self.assertEqual((self.root / "provider").read_text(), "config")

    def test_damaged_committed_snapshot_is_retained(self):
        self.run_scenario("corrupt")
        self.run_scenario("retain")
        self.assertTrue((self.root / "BackupRestore/in-progress.json").exists())

    def test_logout_and_manual_delete_do_not_resurrect_on_restart(self):
        for case in ("logout", "manual", "last"):
            with self.subTest(case=case):
                remaining = "" if case == "last" else "pref"
                self.assertEqual(self.run_scenario(case), remaining + "|")
                if remaining:
                    self.assertNotIn("login", self.backup.read_text())
                else:
                    self.assertFalse(self.backup.exists())
                self.assertEqual(self.run_scenario("cold"), remaining + "|" + remaining)

    def test_only_empty_cold_start_can_restore_valid_cookies(self):
        self.backup.parent.mkdir()
        records = ("example.com\tFALSE\t/\tTRUE\t4102444800\tlogin\ttoken\n"
                   "example.com\tFALSE\t/\tTRUE\t1\texpired\told\n")
        self.backup.write_text(records)
        self.assertEqual(self.run_scenario("cold"), "login|login")
        self.assertNotIn("expired", self.backup.read_text())
        self.assertEqual(self.run_scenario("warm"), "pref|")
        self.assertNotIn("login", self.backup.read_text())
        self.run_scenario("clear")
        self.assertEqual(self.run_scenario("cold"), "|")

    def test_empty_runtime_and_clear_during_startup(self):
        self.backup.parent.mkdir()
        for case in ("sync-only", "clear-during-set"):
            with self.subTest(case=case):
                self.backup.write_text("example.com\tFALSE\t/\tTRUE\t4102444800\tlogin\ttoken\n")
                expected = "|" if case == "sync-only" else "|login"
                self.assertEqual(self.run_scenario(case), expected)
                self.assertFalse(self.backup.exists())
                self.assertEqual(self.run_scenario("cold"), "|")

    def test_clear_all_blocks_remaining_restores_before_remove_data_callback(self):
        self.backup.parent.mkdir()
        self.backup.write_text("".join(
            f"example.com\tFALSE\t/\tTRUE\t4102444800\tlogin{i}\ttoken\n" for i in range(3)))
        self.assertRegex(self.run_scenario("clear-window"), r"^\|login[0-2]$")
        self.assertFalse(self.backup.exists())
        self.assertEqual(self.run_scenario("cold"), "|")


class BackupWiringTests(unittest.TestCase):
    def test_production_entry_points(self):
        exporter = source("Backup/BackupExporter")
        self.assertLess(exporter.index("try encryptStagedMembers("), exporter.index("try appendStagedMembers("))
        self.assertLess(exporter.index("try appendStagedMembers("), exporter.index("integrity: writer.integrity"))
        self.assertIn("if let failure = blobStore.exportFailure { throw failure }", exporter)
        self.assertIn("try blobStore.rehydrate(", exporter)
        self.assertLess(exporter.index("try blobStore.verifyPackagedBlobs("), exporter.index("integrity: writer.integrity"))
        self.assertIn("BackupRestoreJournal.commitSnapshot(", source("Backup/BackupImporter+Categories"))
        manager = source("BrowserUse/BrowserUseManager")
        self.assertLess(manager.index("CookieBackupStore.shared.start()"), manager.index("func execute(action"))
        self.assertIn("await CookieBackupStore.shared.syncIfNeeded()", manager)
        clear = source("BrowserUse/BrowserManagementView").split("private func clearAllCookies()", 1)[1]
        self.assertLess(clear.index("CookieBackupStore.shared.beginClearAll()"), clear.index("dataStore.removeData("))
        self.assertLess(clear.index("dataStore.removeData("), clear.index("CookieBackupStore.shared.forgetAll()"))


if __name__ == "__main__":
    unittest.main()
