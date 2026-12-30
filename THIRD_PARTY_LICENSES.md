# Third-Party Licenses

Psyche bundles, links, or depends on the following third-party components. Direct Swift package versions are listed from the [app lockfile](src/ios/Psyche.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). An upstream license applies to its own component.

## On-device notices

Open the Psyche page in iOS Settings and select **Open Source Licenses**. The [package notices](docs/licenses/Dependencies.json) cover the Swift products and the Go modules selected for the iOS target. [Bundled notices](docs/licenses/Bundled.json) include project attribution, fonts, native libraries, voice processing components, the Alpine package list and additional license texts. See [build instructions](BUILDING.md#open-source-notices) for updating the snapshots.

## Project lineage

Psyche builds on [OpenMinis](https://github.com/OpenMinis/OpenMinis) ([GPL-3.0](LICENSE)). The original Psyche repository recorded the initial import in commit `ff532b97f63cc14659af6c4de066d6c718b4e134`. The exact upstream import revision was not recorded. Psyche changes include the iOS interface, Bot and room coordination, provider configuration and persistence. See the [history](https://github.com/imnotzhien/Psyche/commits/main/) for changes.

## Artwork and motion

| Component | Version / Source | License | Notes |
|---|---|---|---|
| [Bloub](https://github.com/meowsora/bloub) | `83cfdbc8d8df77d43145796a80608363c0780134` | [MIT](src/ios/Agent/Bots/Bloub-LICENSE.txt) | Flat engine bundled from packages/core, rendered with JavaScriptCore and Core Graphics |

## Native dependencies (`deps/`)

| Component | Version / Source | License | Notes |
|---|---|---|---|
| [iSH (ARM64 fork)](https://github.com/54zhien/ish-arm64/tree/8a61cd5d3a6e226d6a56cfd556123b8658225f69) | [Pinned revision](deps/ish-arm64.rev) fetched into `deps/ish` | **GPL-3.0** (post-`0e3a414` contributions also under GPL-2.0), with [additional terms](docs/licenses/iSH-LICENSE.IOS) covering iSH ([license](docs/licenses/iSH-LICENSE.md)) | Linux usermode emulation on iOS (ARM64 fork, aarch64 guest); core reason the app is GPLv3 |
| [TinyASR](https://github.com/dkaraush/tinyasr) | [Pinned revision](deps/tinyasr.rev), built with the Rust C API | **Apache-2.0** | Local recognition with TinyPar formatting. [Language models](https://huggingface.co/TelegramMessenger/TinyASR) download on demand. |
| [Silero VAD](https://github.com/snakers4/silero-vad) | `silero_vad.onnx` from the TinyASR model repository | **MIT** | Voice activity detection for TinyASR |
| [rclone](https://github.com/rclone/rclone) | v1.75.0 (`deps/rclone-mobile/go.mod`), built by `deps/build_rclone_ios.sh` | **MIT**. Its Go module dependencies are mostly MIT / BSD / Apache-2.0 / ISC, plus **MPL-2.0** (`hashicorp/go-retryablehttp`, `go-cleanhttp`, `go-multierror`, `errwrap`, `go-uuid`, through the S3 backend) and **LGPL-3.0** (`cloudsoda/sddl`, through the SMB backend); versions pinned in `go.sum` | Backup remote destinations. Go links everything statically into one `Rclone.xcframework`; the source of every module is fetched from `go.sum` when building |
| [Tailscale](https://github.com/tailscale/tailscale) | `tailscale.com` v1.94.2 (`deps/rclone-mobile/go.mod`), with [wireguard-go](https://github.com/tailscale/wireguard-go) and the [gVisor](https://github.com/google/gvisor) network stack | **BSD-3-Clause** (wireguard-go **MIT**, gVisor **Apache-2.0**) | Embedded Tailscale node (`deps/rclone-mobile/tsnet`) for Settings > Network, statically linked into the same Go library as rclone; built with `ts_omit_logtail,ts_omit_portmapper` (no log upload, no UPnP / NAT-PMP). Signs in to the user's own Tailscale account; no control server is bundled |
| [FFmpeg](https://ffmpeg.org) | 6.1.2, built by `deps/build_ffmpeg.sh` | **LGPL-2.1-or-later** (built without `--enable-gpl` / `--enable-nonfree`) | Dynamic frameworks on iOS; keep the LGPL configuration |
| [LAME](https://lame.sourceforge.io) | 3.100, vendored at `deps/lame-3.100` | **LGPL-2.0-or-later** | MP3 encoder linked into FFmpeg. This source distribution omits upstream sample audio and its comparison targets. |
| [cppjieba](https://github.com/yanyiwu/cppjieba) | vendored at iOS `Vendor/cppjieba` | **MIT** | Chinese word segmentation (header-only + dictionaries) |
| Alpine Linux minirootfs | downloaded at build time by `deps/prepare_alpine_rootfs.sh` | Aggregate of package licenses (musl **MIT**, BusyBox **GPL-2.0**, etc.) | Not stored in this repo; bundled into app builds as the default rootfs |
| Alpine packages for the AOJIT restore (`busybox`, `busybox-binsh`, `ssl_client` 1.37.0-r8; `musl`, `musl-utils` 1.2.5-r8) | Original signed Alpine 3.21 packages, vendored as binaries in `src/ios/AOJITRestore/` | **GPL-2.0-only** (BusyBox, ssl_client), **MIT** (musl) | Used by `restore.sh` to put a rootfs back on the exact builds the AOT images match; the Alpine mirror no longer carries these builds. Corresponding source: Alpine aports `main/busybox` and `main/musl` at the 3.21 release, and upstream [busybox.net](https://busybox.net) / [musl.libc.org](https://musl.libc.org) |

## iOS — Swift Package Manager dependencies

Direct packages declared in `src/ios/Psyche.xcodeproj`:

| Package | Version | Repository | License |
|---|---|---|---|
| SwiftAnthropic | 2.2.0 (exact) | https://github.com/jamesrochabrun/SwiftAnthropic | **MIT** |
| swift-cmark (`cmark-gfm`, `cmark-gfm-extensions`) | 0.9.0 | https://github.com/swiftlang/swift-cmark | **BSD-2-Clause** (with some MIT-licensed vendored files, see its `COPYING`) |
| SwiftMath | 1.8.1 | https://github.com/mgriebling/SwiftMath | **MIT** |
| RealTimeCutVADLibrary | 1.0.14 | https://github.com/helloooideeeeea/RealTimeCutVADLibrary | **MIT** |
| Kingfisher | 8.3.2 (exact) | https://github.com/onevcat/Kingfisher | **MIT** |
| Yams | 6.0.2 (exact) | https://github.com/jpsim/Yams | **MIT** |
| swift-collections (DequeModule) | 1.7.8 | https://github.com/apple/swift-collections | **Apache-2.0 with Runtime Library Exception** |
| Pow | 1.0.6 (exact) | https://github.com/EmergeTools/Pow | **MIT** |
| SwiftCSV | 0.10.0 (exact) | https://github.com/swiftcsv/SwiftCSV | **MIT** |
| Sentry | 8.55.1 (exact) | https://github.com/getsentry/sentry-cocoa | **MIT** |

RealTimeCutVADLibrary bundles [ONNX Runtime](https://github.com/microsoft/onnxruntime) (**MIT**), the [WebRTC audio processing](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing) module (**BSD-3-Clause**) and the [Silero VAD](https://github.com/snakers4/silero-vad) model (**MIT**).

The iOS app links the ten packages above. SwiftAnthropic also resolves AsyncHTTPClient and its dependency graph for Linux. These lockfile entries are excluded from the iOS license list. SwiftAnthropic 2.2.0 identifies MIT in its README. The bundled license text comes from the [author’s later license file](https://github.com/jamesrochabrun/SwiftAnthropic/blob/49738c96701d3a8a5dd3199cd120d499bbcaecb5/LICENSE).

## Bundled web/UI assets

| Asset | Location | License |
|---|---|---|
| [JetBrains Mono Medium 2.304](https://github.com/JetBrains/JetBrainsMono/tree/v2.304) | iOS `src/ios/Resources/JetBrainsMono-Medium.ttf` | [SIL Open Font License 1.1](src/ios/Resources/JetBrainsMono-OFL.txt) |
| [KaTeX 0.16.21](https://github.com/KaTeX/KaTeX/tree/v0.16.21) with mhchem | iOS `src/ios/Resources/KaTeX/` | **MIT** (KaTeX), **Apache-2.0** (mhchem) |
| jieba dictionaries | iOS bundle | **MIT** (cppjieba distribution) |
| [models.dev](https://github.com/sst/models.dev) catalogue snapshot | iOS bundle (`src/ios/Resources/models-dev-api.json`, an offline copy of `https://models.dev/api.json`, refreshed at run time) | **MIT** |
| [tiktoken](https://github.com/openai/tiktoken) `cl100k_base` BPE ranks | iOS `src/ios/Shared/cl100k_base.tiktoken`; the tokenizer in `BPETokenizer.swift` is ported from tiktoken | **MIT** |
| [theSVG](https://github.com/glincker/thesvg) provider marks | [Pinned source SVGs](branding/provider-logos/sources.json), rendered into the iOS asset catalog | [MIT](branding/provider-logos/theSVG-LICENSE.txt). Brand names and marks remain the property of their respective owners. |
| [models.dev](https://github.com/anomalyco/models.dev) SubQ provider mark | [Pinned source SVG](branding/provider-logos/sources.json), rendered into the iOS asset catalog | [MIT](branding/provider-logos/modelsDev-LICENSE.txt). Brand names and marks remain the property of their respective owners. |
| [Lobe Icons](https://github.com/lobehub/lobe-icons) model marks | [Pinned source SVGs](branding/provider-logos/sources.json) for Hunyuan, Muse, Gemma, Meta, Wenxin, LongCat, Spark, Nova, Yi, OpenCode, TypeSafe AI and Reflection | [MIT](branding/provider-logos/LobeIcons-LICENSE.txt). Brand names and marks remain the property of their respective owners. |

## Upstream behavior ports

Parts of Psyche's multi-bot runtime are adapted from open-source projects (source-code ports with modifications for Psyche's iOS architecture):

| Project | License | Adapted areas |
|---|---|---|
| [OpenMausBot](https://github.com/milind-soni/OpenMausBot) — Copyright 2026 Milind Soni and OpenMausBot contributors | **Apache-2.0** (including its `NOTICE` attributions) | `src/ios/Agent/Bots/` (bot models, room engine, handoff ledger/coordinator, prompt builder, thread tools, compaction summary, context rebuild, main-thread runtime) and related chat-runtime integration |
| [OpenBot](https://github.com/CopilotKit/OpenBot) — Copyright (c) 2026 CopilotKit | **MIT** | Bot prompt guidance, bot templates, bot guides/`read_guide`, context-summary helpers, and related chat-runtime integration in `src/ios/Agent/` |

The initial Bot port adapted upstream code to Swift in commit `2cdbec39c95eaeff3970e2f6c7ab32a3d53d349b` of the original Psyche repository. Its exact upstream commit IDs were not recorded. The bundled attribution documents below are from snapshots dated to the initial port period. They identify where the notices came from. Individual files may have been adapted from other revisions.

- [OpenMausBot snapshot](https://github.com/milind-soni/OpenMausBot/tree/63c35e8522c0864a6578f962b5cdd5a54729df8a) · [Apache 2.0](docs/licenses/OpenMausBot-LICENSE.txt) · [upstream NOTICE](docs/licenses/OpenMausBot-NOTICE.txt). The full upstream notice also lists components outside the Psyche port.
- [OpenBot snapshot](https://github.com/CopilotKit/OpenBot/tree/db5fd28aefcb3cda78784fe5c45f080dcbb43928) · [MIT license](docs/licenses/OpenBot-LICENSE.txt).
