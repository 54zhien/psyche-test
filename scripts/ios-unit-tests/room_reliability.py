"""Exercise the app's room schema and writes in SQLite, with no device data."""
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
import sys

SRC = Path(__file__).resolve().parents[2] / "src/ios/Agent"
SCHEMA = (SRC / "Chat/ChatStore+Schema.swift").read_text(encoding="utf-8")
ROOMS = (SRC / "Bots/ChatStore+Rooms.swift").read_text(encoding="utf-8")


def block(source, name):
    return source.split(name, 1)[1].split('"""', 2)[1]


def room_schema():
    # Swift also constructs revision triggers from a list of events. Expand
    # those statements so this harness exercises the same SQLite triggers.
    statements = [
        s for s in re.findall(r'exec\("""(.*?)"""\)', SCHEMA, re.S)
        if re.match(r'\s*CREATE (?:TABLE|TRIGGER) IF NOT EXISTS (?:bot_room|bots\b)', s)
        and r"\(" not in s
    ]
    events = re.findall(r'\("([a-z_]+)", "(AFTER [^"]+)", "([^"]+)"\)', SCHEMA)
    template = block(SCHEMA, "for (name, event, room) in revisionEvents")
    for name, event, room in events:
        statements.append(template.replace(r"\(name)", name).replace(r"\(event)", event)
                          .replace(r"\(room)", room))
    statements.extend(re.findall(
        r'exec\("(CREATE INDEX IF NOT EXISTS idx_bot_room[a-z_]+ ON bot_room[a-z_]+\([^"]+\))"\)',
        SCHEMA))
    return statements


class RoomReliability(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.execute("PRAGMA foreign_keys=ON")
        for sql in room_schema():
            self.db.execute(sql)
        self.db.execute("ALTER TABLE bot_rooms ADD COLUMN room_settings_json TEXT")
        self.upsert = block(ROOMS, "let upsertSQL").replace(
            r"\(Self.roomSelectColumns)", block(ROOMS, "let roomSelectColumns"))
        self.insert = block(ROOMS, "let insertSQL").replace(
            r"\(Self.roomMessageSelectColumns)", block(ROOMS, "let roomMessageSelectColumns"))
        self.room = ["demo", "Demo", "", "", "{}", 1, "{}", "{}", None, 1, 1, "{}"]
        self.db.execute(self.upsert, self.room)
        self.message = ["m", "demo", "person", "user", "User", "Hello", "[]", 1, 2, "[]"]

    def test_revision_follows_committed_room_changes(self):
        def revision():
            return self.db.execute(
                "SELECT revision FROM bot_room_sync_revisions WHERE room_id='demo'"
            ).fetchone()[0]
        initial = revision()
        self.db.execute(self.insert, self.message)
        self.assertGreater(revision(), initial)
        self.db.commit()
        saved = revision()
        self.db.execute("UPDATE bot_room_messages SET text='edited' WHERE id='m'")
        self.assertGreater(revision(), saved)
        self.db.rollback()
        self.assertEqual(revision(), saved)

    def test_late_delivery_cannot_outlive_room(self):
        self.db.execute("DELETE FROM bot_rooms WHERE id='demo'")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(self.insert, self.message)

    def test_delayed_room_snapshot_cannot_undo_delete(self):
        self.db.execute("DELETE FROM bot_rooms WHERE id='demo'")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(self.upsert, self.room)

    def test_duplicate_id_never_replaces_original(self):
        self.db.execute(self.insert, self.message)
        self.message[5] = "overwritten"
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(self.insert, self.message)
        self.assertEqual(self.db.execute("SELECT text FROM bot_room_messages").fetchone(), ("Hello",))


def room_import_fixture():
    # Exercise the production reader, staging, import loop and savepoint.
    # The fixture uses an in-memory ChatStore and has no attachment blobs.
    source = (SRC / "Backup/BackupImporter+Categories.swift").read_text(encoding="utf-8")
    reader = source[source.index("final class BackupJSONLReader"):source.index("extension BackupImporter {")]
    restore = source[source.index("    private func importRooms("):source.index("    // MARK: - Bots")]
    # ChatStore is synchronous in this fixture.
    restore = restore.replace("await store.", "store.")
    return """
import Foundation
private let logger = AppLogger(category: "Backup")
extension ChatStore {
    static let shared = ChatStore(schema: try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))
}
enum BackupBlobStore {
    static func sha256OfFile(at url: URL) throws -> String { fatalError("unexpected attachment") }
}
""" + reader + """
struct BackupImporter {
    enum ImportError: Error { case unreadablePackage(String) }
    func copyRestoreBlob(from: URL, to: URL) throws { fatalError("unexpected attachment") }
""" + restore.replace("private func importRooms(", "func importRooms(") + "}\n"


@unittest.skipUnless(sys.platform == "linux" and shutil.which("swiftc"), "WSL Swift fixture")
class SwiftRoomStore(unittest.TestCase):
    def test_room_store(self):
        # CI links the same fixture on macOS. Linux needs a module map for
        # its SQLite runtime and the fixture logger in place of os.log.
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            header = Path("/usr/include/sqlite3.h")
            if not header.exists():
                sdk = Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms"
                header = sdk / "iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
            (tmp / "module.modulemap").write_text(f'module SQLite3 [system] {{ header "{header}" export * }}\n')
            schema = tmp / "rooms.sql"
            schema.write_text(";\n".join(room_schema()) + ";\n")
            rooms = tmp / "ChatStore+Rooms.swift"
            rooms.write_text(ROOMS.replace("import os.log\n", ""))
            sources = [SRC / "Bots" / (name + ".swift") for name in (
                "BotModels", "BotPeerRoster", "BotRoomEngine", "BotRoomModels", "RoomSyncDocument",
                "ChatStore+RoomCloud", "ChatStore+RoomDeliveries", "ChatStore+RoomHistory")]
            importer = tmp / "RoomImport.swift"
            importer.write_text(room_import_fixture())
            binary = tmp / "check-rooms"
            subprocess.run(["swiftc", "-parse-as-library", "-I", tmp, "-Xlinker", "-l:libsqlite3.so.0",
                            "-D", "ROOM_IMPORT_TESTS", *sources, rooms, importer, SRC / "Backup/BackupFormat.swift",
                            Path(__file__).with_name("room_store.swift"), "-o", binary], check=True, timeout=120)
            subprocess.run([binary, schema], check=True, timeout=30,
                           env={**os.environ, "HOME": directory, "XDG_DATA_HOME": directory})


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--schema":
        statements = room_schema()
        Path(sys.argv[2]).write_text(";\n".join(statements) + ";\n", encoding="utf-8")
    else:
        unittest.main()
