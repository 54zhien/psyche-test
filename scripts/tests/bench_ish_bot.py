"""Offline Swift microbenchmarks. Run: python3 -B scripts/tests/bench_ish_bot.py"""
import argparse
from pathlib import Path
import re
from statistics import median
import subprocess
import sys
import tempfile

from test_chat_review import IOS, method, src


def adapters():
    # Compile the real synchronous tail of runRaw (including its helpers).
    # Omit the app, shell launch, credentials, UI and filesystem side effects.
    shell = "Agent/Chat/AIChatViewModel+ISHCommand.swift"
    code = src(shell)
    after_exit = code.index("\n", code.index("await ShellCommandRingBuffer.shared.didExit("))
    limit = next(line for line in src("Agent/Chat/AIChatViewModel.swift").splitlines()
                 if "static let kMaxToolResultChars =" in line)
    paths = "\n".join(re.findall(r"^    nonisolated static let psyche\w+LinuxDir = .+$",
                                 src("Agent/Chat/AIChatViewModel+Misc.swift"), re.M))
    bot_id = method("Agent/Bots/BotDirectoryLayout.swift", "nonisolated static func isValidBotId(")
    command_result = method(shell, "struct CommandResult {")
    return f"""
import Foundation
enum BotDirectoryLayout {{
    static let botsRootURL = URL(fileURLWithPath:
        "/var/mobile/Containers/Shared/AppGroup/fixture/Psyche/bots", isDirectory: true)
    static func ensureDirectories(for botId: String) {{}}
{bot_id}
}}
enum AIChatViewModel {{
    static let psychePersistentBase = URL(fileURLWithPath:
        "/var/mobile/Containers/Data/Application/fixture/Library/PsycheChat/psyche", isDirectory: true)
{paths}
{limit}
{command_result}
    static func finish(_ result: CommandResult) -> CommandResult {{
{code[after_exit:]}"""


def room_benchmark(tmp, binary):
    """Use the same schema and unrelated app stubs as the standalone room checks."""
    tests = Path(__file__).resolve().parents[1] / "ios-unit-tests"
    schema = tmp / "rooms.sql"
    subprocess.run([sys.executable, "-I", tests / "room_reliability.py", "--schema", schema], check=True)
    fixture = tmp / "Support.swift"
    fixture.write_text((tests / "room_store.swift").read_text(encoding="utf-8").split("@main", 1)[0],
                       encoding="utf-8")
    names = ["BotModels", "BotPeerRoster", "BotRoomEngine", "BotRoomModels", "RoomSyncDocument",
             "ChatStore+RoomCloud", "ChatStore+RoomDeliveries", "ChatStore+RoomHistory"]
    sources = [IOS / "Agent/Bots" / (name + ".swift") for name in names]
    rooms = IOS / "Agent/Bots/ChatStore+Rooms.swift"
    flags = ["-lsqlite3"]
    if sys.platform.startswith("linux"):
        # os.log is only imported. The fixture supplies the app's logger.
        portable = tmp / rooms.name
        portable.write_text(rooms.read_text(encoding="utf-8").replace("import os.log\n", ""), encoding="utf-8")
        rooms = portable
        header = Path("/usr/include/sqlite3.h")
        if not header.is_file():
            header = (Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer"
                      / "Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h")
        if not header.is_file():
            raise SystemExit("The room benchmark needs sqlite3.h. Install libsqlite3-dev.")
        (tmp / "module.modulemap").write_text(
            f'module SQLite3 [system] {{ header "{header}" export * }}\n', encoding="utf-8")
        flags = ["-I", tmp, "-Xlinker", "-l:libsqlite3.so.0"]
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-swift-version", "5", *flags,
                    *sources, rooms, fixture, Path(__file__).with_name("RoomStoreBench.swift"),
                    "-o", binary], check=True)
    return [binary, schema]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=9, help="number of fresh processes")
    parser.add_argument("--rooms", action="store_true", help="benchmark SQLite restore, paging and delivery queries")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    sources = ["iSH/Terminal/ANSIParser.swift", "Agent/ISH/PsycheFsRouter.swift",
               "Agent/Chat/PsycheURLScope.swift", "Agent/Bots/BotRecallTool.swift",
               "Agent/Bots/BotPeerRoster.swift", "Agent/Bots/BotRoomEngine.swift"]
    print(subprocess.check_output(["swiftc", "--version"], text=True).strip())
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / "bench"
        if args.rooms:
            command = room_benchmark(Path(tmp), binary)
        else:
            fixture = Path(tmp) / "Adapters.swift"
            fixture.write_text(adapters(), encoding="utf-8")
            subprocess.run(["swiftc", "-O", "-whole-module-optimization",
                            *(IOS / path for path in sources), fixture,
                            Path(__file__).with_name("ISHBotBench.swift"), "-o", binary], check=True)
            command = [binary]
        samples = {}
        for _ in range(args.runs):
            output = subprocess.check_output(command, text=True)
            if not output.strip():
                raise RuntimeError("Benchmark produced no measurements")
            for line in output.splitlines():
                name, size, signature, ns = line.split()
                samples.setdefault((name, size, signature), []).append(int(ns) / 1e6)
    print("case input signature median_ms MAD_ms min_ms max_ms samples_ms")
    for key, values in samples.items():
        if len(values) != args.runs:
            raise RuntimeError(f"Inconsistent inputs or results for {key}")
        mid = median(values)
        mad = median(abs(x - mid) for x in values)
        print(*key, *(f"{x:.3f}" for x in (mid, mad, min(values), max(values), *values)))


if __name__ == "__main__":
    main()
