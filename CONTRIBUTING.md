# Contributing to Psyche

English and Chinese issues and pull requests are welcome. See [BUILDING.md](BUILDING.md) for the device build and [release notes](https://github.com/imnotzhien/Psyche/releases) for published changes.

## Find the code

| Area | Start here |
| --- | --- |
| App launch and navigation | [PsycheApp](src/ios/PsycheApp.swift), [home and rooms](src/ios/Views/ContentView), [chat](src/ios/Views/Chat/AIChatView) |
| Conversations | [turns and SQLite persistence](src/ios/Agent/Chat), [message list](src/ios/Agent/MessageList), [Markdown](src/ios/Views/Chat/Markdown) |
| Bots and providers | [Bot runtime and approvals](src/ios/Agent/Bots), [models and authentication](src/ios/Providers) |
| Data portability | [backup and restore](src/ios/Agent/Backup), [sync](src/ios/Agent/Sync), [file provider](src/ios/FileProvider) |
| Shell and tools | [iSH integration](src/ios/iSH), [native tools](src/ios/NativeOffloads), [guest commands](src/ios/default_mount/usr/local) |
| Build inputs | [dependency builds](deps), [scripts](scripts), [shared formats and examples](src/shared) |

## Report a problem

Search [existing issues](https://github.com/imnotzhien/Psyche/issues) first. Include a short reproduction using sample content, the expected and actual behavior, and the version, build and environment shown in **Settings → About**. For model issues, name the protocol, model and credential type without including the key or the full endpoint. Follow [SECURITY.md](SECURITY.md) for private reports.

## Make a change

1. Fork the repository and create a focused branch from `main`. For substantial changes, describe the user flow and compatibility tradeoffs in an issue first.
2. Follow the surrounding Swift, Objective-C, Go or shell conventions. Keep private config, generated binaries, diagnostic logs and local workspaces out of Git.
3. Check the effect on existing data. For changes to storage, backups or sync, explain what happens after interruption, retry and upgrade. For provider or tool changes, document which data can leave the device and how the user controls it.
4. Update user-facing strings in the [string catalog](src/ios/Localizable.xcstrings) following [localization guidance](src/ios/LOCALIZATION_STYLE.md). Include the source and license for new assets or libraries in [third-party credits](THIRD_PARTY_LICENSES.md).
5. Explain what you verified. Distinguish source review, compilation, simulator behavior, device behavior and live provider results. Note anything you could not verify. For visual changes attach screenshots with synthetic data.

## Review the affected paths

- **Chat and sync** — follow a change from the SQLite write through the outbound record and inbound merge. Check that retries preserve message order, attachments and delete markers.
- **UI** — keep focus and navigation state with the owning screen. Ensure floating panels release touches when dismissed and interactive navigation restores the previous screen’s gestures.
- **Project files** — check target membership, build scripts and references when moving a file. Some standalone checks read source text directly, including section markers.
- **Localization** — keep edits to the affected keys and translations. Preserve placeholders and the catalog’s existing formatting.

## Existing checks

Use the checks relevant to your change. The [workflow](.github/workflows/ios-build.yml) shows the full runner configuration. Use an isolated development environment and avoid real accounts, production CloudKit data and personal backups.

| Area | Existing entry point |
| --- | --- |
| Storage isolation | `python3 -I scripts/ios-unit-tests/static_check.py` |
| Offline chat, Bot and shell regressions | `python3 -B -m unittest discover -s scripts/tests -v` |
| Bot room schema and rollback | `python3 -I scripts/ios-unit-tests/room_reliability.py` |
| iSH metadata and file snapshots | `bash scripts/ios-unit-tests/FakeFSMetadataTests.sh` |
| MCP CLI | In a Python environment with `httpx`, run `python3 -B -m unittest discover -s scripts/tests/psyche-mcp-cli -v` |
| Go networking | From `deps/rclone-mobile`, run `go test -tags ts_omit_logtail,ts_omit_portmapper ./netfs ./nethub ./rcloneroute ./tsnet` |
| Isolated iOS unit host | On macOS, see [ios-unit-tests.sh](scripts/ios-unit-tests.sh) for prerequisites and options |
| Device build | See [compiling without signing](BUILDING.md#compile-without-signing) |

### Offline performance checks

Run these from the repository root with Python 3, Swift, a C compiler and SQLite development headers. The fixtures use synthetic messages and temporary files. On Linux, the SQLite checks can also use an installed xtool iPhoneOS SDK header alongside the host SQLite runtime.

```sh
python3 -B scripts/tests/bench_ish_bot.py --runs 7
python3 -B scripts/tests/bench_ish_bot.py --rooms --runs 7
bash scripts/ios-unit-tests/FakeFSMetadataTests.sh --bench
```

The first command measures path routing, shell output, terminal parsing, Bot recall and room mentions. The second measures SQLite restore, replay, paging, archival and delivery queries. The third checks metadata and file scans, including atomic replacements with unchanged modification times. Compare medians on the same host and check the result signatures before comparing timings. Device frame times and app memory use need a separate device run.

After changing `deps/ish-patches`, rebuild the iSH headers and libraries together on macOS. Use `bash scripts/prepare-ios.sh --ish-only` for the pinned checkout, then `bash deps/build_ish.sh --all` for device and arm64 simulator. The failed-launch cleanup requires the patched kernel.

Keep reviews specific to the change, respect contributors and avoid sharing private conversations or identifying details. By contributing, ensure you have the right to make your changes available under the project's [GPL-3.0 license](LICENSE). Preserve notices for third-party material.
