"""Psyche review regressions. Only synthetic inputs and in-memory databases."""
from pathlib import Path
import platform
import sqlite3
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "src/ios"


def src(rel):
    return (IOS / rel).read_text(encoding="utf-8")


def method(file, signature):
    """Extract a type member, up to its closing brace at the base indent."""
    code = src(file)
    first = code.index("    " + signature)
    return code[first:code.index("\n    }", first) + 6] + "\n"


STORE = "Agent/Chat/ChatStore+Messages.swift"
HELPERS = "Agent/Chat/ChatStore+Helpers.swift"
SEND = "Agent/Chat/AIChatViewModel+Send.swift"
ENTITY = "Agent/Intents/UserMessageEntity.swift"


def sqlite_flags(out):
    if platform.system() != "Linux":
        return [], []
    # Minimal WSL installations may have the runtime and xtool SDK only.
    header = Path("/usr/include/sqlite3.h")
    if not header.exists():
        sdk = Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms"
        header = sdk / "iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
    if not header.is_file():
        raise FileNotFoundError("Swift SQLite fixtures need sqlite3.h from libsqlite3-dev or the xtool SDK")
    (out / "module.modulemap").write_text(f'module SQLite3 [system] {{ header "{header}" export * }}\n')
    return ["-I", str(out)], ["-Xlinker", "-l:libsqlite3.so.0"]


def transaction_fixture():
    # Compile the same production methods in the interactive and optimized checks.
    template = src("PsycheTests/Standalone/ChatTransactionFixture.swift.in")
    methods = "".join(method(STORE, name) for name in (
        "func appendMessage(", "func appendMessages(", "func truncateForRetry(",
        "private func removeVerifiedTail("))
    methods += "".join(method(HELPERS, "func " + name + "(") for name in (
        "nextSortOrder", "touchSession", "bindText", "bindOptionalText"))
    identity = method(ENTITY, "static func identifier(") + method(ENTITY, "static func decode(")
    return template.replace("// STORE_METHODS", methods).replace("// ENTITY_METHODS", identity)


class ReviewRegressionTests(unittest.TestCase):
    def test_share_does_not_read_or_emit_secrets(self):
        export = method("Providers/ProviderConfigStore+Instances.swift", "func exportInstanceJSON(")
        for key in ("Keychain", "apiKey", "oauthToken", "manualOAuthToken", "oauthEmail",
                    "extraBodyParams", "customHeaders", "customUserAgent"):
            self.assertNotIn(key, export)
        for part in ("user", "password", "query", "fragment"):
            self.assertIn(f"components.{part} == nil", export)
        self.assertIn("components.path.isEmpty", export)
        self.assertIn("entry.overrides.maxThinkingLevel", export)
        self.assertIn("entry.overrides.temperature", export)

    def test_drafts_do_not_share_files(self):
        edit = src("Agent/Chat/AIChatViewModel+EditMessage.swift")
        self.assertIn("draftBeforeEdit = SuspendedDraft", edit)
        self.assertIn("attachments = draft.attachments", edit)
        self.assertIn("pastedTexts = draft.pastes", edit)
        self.assertIn("attachments = restored", edit)
        self.assertNotIn("removeItem(at: cacheURL)", edit)
        send = src(SEND)
        self.assertLess(send.index("guard let persistedId"), send.index("self.cutAtUserBubble("))
        self.assertLess(send.index("guard let persistedId"), send.index("try await self.runAgentLoop("))
        self.assertLess(send.index("guard let persistedId"), send.index("Self.cleanupAttachmentFiles(pendingAttachments)"))

    def test_verified_tail_and_retention(self):
        append = method(STORE, "func appendMessages(")
        self.assertNotIn("pruneOldMessages", append)
        query = method(STORE, "private func removeVerifiedTail(").split('"""')[1]
        with sqlite3.connect(":memory:") as db:
            db.execute("CREATE TABLE messages(id TEXT,session_id TEXT,sort_order INTEGER,created_at INTEGER)")
            db.executemany("INSERT INTO messages VALUES(?,?,?,?)",
                           ((str(i), "a", i, i) for i in range(2051)))
            db.execute("INSERT INTO messages VALUES('other','b',3000,3000)")
            self.assertEqual([row[0] for row in db.execute(query, ("a", 2))], ["2050", "2049"])
            self.assertEqual(db.execute("SELECT COUNT(*) FROM messages WHERE session_id='a'").fetchone()[0], 2051)

    def test_shortcuts_use_stable_ids_and_lock_policy(self):
        retry = src("Agent/Intents/RetryRunIntent.swift")
        self.assertIn("chosenEntity.sessionId == session.id", retry)
        self.assertIn("targets.allSatisfy({ $0.historyAnchorId == anchor })", retry)
        self.assertIn("expectedMessageID: key.message", retry)
        self.assertNotIn("userMessages.last!", retry)
        for name in ("AskPsyche", "FollowUpSession", "RetryRun", "GetSessionStatus", "OpenSession",
                     "SendPrompt", "QuickTask", "SaveEnvVar"):
            self.assertIn("requireShortcutAccess", src("Agent/Intents/" + name + "Intent.swift"))
        for name in ("SessionEntity", "ListSessionsIntent", "UserMessageEntity"):
            self.assertIn("permitsShortcut", src("Agent/Intents/" + name + ".swift"))

    def test_model_detail_preserves_unedited_fields(self):
        save = method("Views/Providers/ProviderInstanceDetailSheets.swift", "private func save()")
        self.assertIn("var newOverrides = current.overrides", save)
        self.assertIn("var updatedBaseModel = current.baseModel", save)
        self.assertNotIn("newOverrides = ModelOverrides()", save)

    def test_remote_images_are_opt_in_and_logs_redacted(self):
        md = "Views/Chat/Markdown/"
        renderer = src(md + "Rendering/MarkdownNSRenderer.swift")
        for value in (r"src=\(source)", r"alt=\(altText)", r"old=\(loadedFp)"):
            self.assertNotIn(value, renderer)
        native = method(md + "Attachments/ImageAttachment.swift", "func beginLoadingIfNeeded(")
        self.assertLess(native.index("guard blockedRemoteURL == nil"), native.index("ChatImageLoader.load"))
        self.assertIn("!remoteLoadApproved, !ChatImageLoader.autoLoad", src(md + "Attachments/ImageAttachment.swift"))

    def test_swift_transactions_and_stable_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            main = out / "main.swift"
            main.write_text(transaction_fixture(), encoding="utf-8")
            if platform.system() == "Darwin":
                subprocess.run(["xcrun", "swift", str(main)], check=True, timeout=100)
            else:
                imports, linker = sqlite_flags(out)
                subprocess.run(["swiftc", "-O", *imports, *linker, main, "-o", out / "check"],
                               check=True, timeout=100)
                subprocess.run([out / "check"], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
