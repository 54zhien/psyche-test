# Building Psyche for iPhone and iPad

[CI workflow](.github/workflows/ios-build.yml)

This guide builds the device app, its Share and File Provider extensions and its widget. The app targets iOS 16.0, the widget targets 16.2, and iCloud Sync needs iOS 17. Use a Mac with Xcode 26 and a matching iOS SDK. The reference build used Xcode 26.6 on macOS 26.

## Prepare a fresh checkout

Install full Xcode, launch it once to finish setup, and install Homebrew. Point the active developer directory at Xcode if necessary. Run these commands from a terminal on macOS.

```bash
git clone https://github.com/imnotzhien/Psyche.git
cd Psyche
xcodebuild -version
xcrun -f metal || xcodebuild -downloadComponent MetalToolchain
brew install meson ninja llvm lld libarchive pkg-config go
go version
# Install stable Rust via https://rustup.rs if needed.
rustup default stable
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
bash scripts/prepare-ios.sh
```

The [Go module](deps/rclone-mobile/go.mod) requires Go 1.25.5 or later. The preparation script fetches the [pinned iSH checkout](deps/ish-arm64.rev) with its submodules and builds LAME, FFmpeg, iSH, the Alpine root filesystem and the Go XCFramework. It creates the provider configuration from the example only if absent. This requires network access and may take a while on a cold machine.

TinyASR requires stable Rust (2024 edition), Cargo and rustup. [The build script](deps/build_tinyasr_ios.sh) fetches the [pinned source](deps/tinyasr.rev), builds device and simulator arm64 static libraries, and downloads only Silero VAD and TinyPar from TelegramMessenger/TinyASR. The app downloads language packs on demand. Move an outdated `deps/tinyasr` checkout aside before preparing a new revision. To rebuild this dependency alone, run `bash deps/build_tinyasr_ios.sh`.

When updating an existing checkout, compare `git -C deps/ish rev-parse HEAD` with `deps/ish-arm64.rev`. If they differ, preserve any local edits and move your old checkout aside before rerunning preparation. The script will not reset a different checkout. See [AOJIT](deps/aot/README.md) for optional pre-recorded images. Local builds without images use the interpreter. CI can record the core set or fall back to the interpreter.

## Compile without signing

```bash
xcodebuild build \
  -project src/ios/Psyche.xcodeproj -scheme Psyche \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  -clonedSourcePackagesDirPath build/SourcePackages \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

The result is `build/DerivedData/Build/Products/Release-iphoneos/Psyche.app`. The checked-in [SwiftPM resolution](src/ios/Psyche.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) pins the dependency graph. For intentional upgrades, resolve packages in Xcode and include the updated lockfile and attribution changes in the same pull request.

## Sign for a device

Open `src/ios/Psyche.xcodeproj` in Xcode and select the **Psyche** scheme. Set your development team for the app, PsycheShare, PsycheFileProvider and AgentWidgetExtension. Use identifiers and provisioning profiles registered to your team.

The repository uses `com.imzhien.psyche`, `group.com.imzhien.psyche` and `iCloud.com.imzhien.psyche`. If you change these for a personal build, update the app and extension identifiers, entitlements, container lookups, callback schemes and background task identifiers together. Search the source for the old identifiers, including the shared container, File Provider and CloudKit code. Check capability availability with your team before relying on sync, notifications, HealthKit, HomeKit, NFC or WeatherKit. Losing the App Group during signing can break sharing between targets.

Select your device and run from Xcode. Configure an API key in the app. Never put live user credentials into a committed configuration, screenshot or issue.

## Apple Music

Enable MusicKit for the app ID used to sign Psyche. MusicKit manages authorization for this app. Never embed an Apple signing key or a music user token. Catalog imports and changes to the synced library require an active Apple Music subscription and Sync Library.

The standard app and its Bot tools use public MusicKit and Apple Music APIs. Imports offer library only, playlist only, or both. If Psyche cannot read the automatic addition setting, the person must check it in Settings → Apps → Music before importing new recordings into a playlist alone. Psyche never toggles it temporarily or deletes unexpected library additions.

The enhanced controls call undocumented MediaPlayer methods and attempt to remove favorites with an undocumented HTTP method. The [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) requires documented APIs, and [App Review Guidelines 2.2 and 2.5.1](https://developer.apple.com/app-store/review/guidelines/) apply to TestFlight. The workflow compiles these controls into TestFlight distribution builds and omits them from App Store distribution builds. [Apple only supports removing favorites in Music](https://support.apple.com/111118). A detected method or a successful build does not establish device support or approval.

| Configuration | Music controls |
| --- | --- |
| Default Debug and Release with **distribution: unsigned** | Public APIs only. Release excludes the device-specific source files. |
| Local Debug with LocalMusic.xcconfig | Experimental. Requires DEBUG and PSYCHE_LOCAL_MUSIC in Swift and Objective-C. |
| Release with **distribution: testflight** | Enhanced. Requires **package_only** and a matching release tag. TestFlightMusic.xcconfig sets PSYCHE_TESTFLIGHT_MUSIC for this archive only. The signed IPA supports both internal and external TestFlight testing. The workflow verifies the selected channel in the signed executable and leaves upload to the owner. |
| Release with **distribution: appstore** | Public APIs only. Requires **package_only** and a matching release tag. TestFlightMusic.xcconfig is not applied, so the enhanced controls are compiled out. The workflow verifies the selected channel in the signed executable and leaves upload to the owner. |

The two auto-add settings affect Music outside Psyche and persist until changed again. Their numeric values are undocumented. The candidate interprets 1 as on and 2 as off, and refuses to write any other starting value. Check both interpretations against Music settings on each supported OS before relying on them. Bot tools can open a review. The person must select the items and confirm removals on the device. An unverified result requires checking Music before trying again.

In the enhanced bridge, non-public property values, class names and selectors are stored as ciphertext and resolved only at runtime; both Objective-C bridge files are compiled with `-fobjc-arc-exceptions` so exception unwinding releases strong locals and partially initialized objects. The build therefore imports no private MediaPlayer symbols and keeps those names out of clear-text strings and Objective-C metadata. Before archiving, the distribution export script (`scripts/ios-testflight.sh`) runs `python3 -I scripts/gen_ps_music_secrets.py --check`, which verifies the generated table and the verifier self-tests. After export it checks the selected channel's mode markers and uses the same generator manifest to scan the app executable for the 13 rejected symbols, private class names, checked selectors and property keys. Generic names shared with public or app code (`persistentID`, `position`, `isFolder`, UIKit data-source selectors, etc.) are classified in the manifest and excluded from the raw binary text scan.

**Remove and rebuild playlist entries** is a separate enhanced action. It requires Sync Library, a known off value for Add Playlist Songs, playable catalog recordings and editable playlists with matching local and cloud order. The review shows the affected positions. A separate acknowledgment and destructive confirmation are required. A failed request to keep playlist entries never starts this action.

Recovery stores a protected, backup-excluded record before deletion. It appends the missing recordings, restores their original positions and checks the library and playlist order on the device and with Apple Music. This is a sequence of changes without an atomic rollback. Reopen the same action to review an interruption. Recovery never repeats a deletion or an unverified write. The read-only device details in Library settings show runtime method signatures and setting values without changing Music.

## Unsigned IPA

Official App Store releases use **distribution: appstore**. All workflow runs are triggered manually.

For a development build without a Mac, open [Actions](https://github.com/54zhien/psyche-test/actions/workflows/ios-build.yml) on a repository where you have permission to run workflows, such as your fork. Choose **Run workflow → Release**, keep **distribution: unsigned** (the default), and enable **package_only** to skip the separate checks. Download the unsigned IPA from that run's artifacts before it expires. Check the commit and configuration, then [sign all four targets](#sign-for-a-device). Anyone with read access to the repository can download the artifact while it is available.

## Open-source notices

The Psyche target builds Settings.bundle offline. When Swift or Go dependencies change, first resolve the Swift packages and prepare the iOS Go module cache, then run the following from the checkout root.

~~~sh
python3 scripts/ios-licenses.py --collect build/SourcePackages/checkouts
~~~

Use your local SourcePackages/checkouts path if it differs. Review the resulting [dependency snapshot](docs/licenses/Dependencies.json). Update [bundled components](docs/licenses/Bundled.json) for native libraries, resources and notices distributed separately from the package checkouts. Paths prefixed with @ refer to files in the repository. [Settings.json](docs/licenses/Settings.json) contains the localized heading and menu label.

## Preparing a release

1. Select the commit and record its full SHA. Review changes to permissions, provider access, the dependency lockfile and [third-party notices](THIRD_PARTY_LICENSES.md). Confirm the source and redistribution terms for bundled components.
2. Build from a clean checkout with the public configuration. On a signed device, verify the first conversation, tool approval, a room reply, and export and restore using sample data. Record the device, OS, provider and any gaps in the release notes.
3. Send the signed archive to App Store Connect. Use TestFlight for beta distribution and select the approved build for a paid release separately. The iOS workflow runs only by manual dispatch. Tags, branch pushes and pull requests do not publish IPAs.

### Release numbering and signing

Run `python3 scripts/ios-calver.py --advance` once per release. Shanghai time determines the date and daily sequence in `YY.MMDD.N`. The build number increases independently. For example, the second release on 25 December 2026 at build 138 reads `26.1225.2(138)`. Use `--rebuild` only when a replacement upload needs a new build number for the same version. Commit the project changes before tagging. A CI retry reads the checked-in version without advancing it.

Release builds in both repositories use the same source revision, marketing version and build number. The [test repository](https://github.com/54zhien/psyche-test) receives the same main commit as [Psyche](https://github.com/imnotzhien/Psyche).

Manually select **Release** and **package_only**, then choose **distribution**:

- **unsigned** (default) builds and uploads an unsigned IPA without signing.
- **testflight** creates a signed IPA for internal and external TestFlight testing, with the enhanced Apple Music controls from TestFlightMusic.xcconfig enabled.
- **appstore** creates a signed IPA for App Store submission using public MusicKit and Apple Music APIs only; TestFlightMusic.xcconfig is not applied.

Signed exports (`testflight` and `appstore`) use a dedicated `ios-YY.MMDD.N-BUILD` or `ios-YY.MMDD.N-BUILD-rc.K` tag and upload a channel-specific encrypted IPA artifact (`Psyche-TestFlight-...` or `Psyche-AppStore-...`). Signing requires authorization for that specific run and the tag-restricted `psyche-testflight` environment. Remove the temporary signing secrets once the job has received them, including on failure. The workflow returns only an encrypted IPA for local verification and upload. Keep the App Store Connect private key off the runner.

## Provider configuration

The public [template](src/ios/Configs/ProviderCustomization.xcconfig.example) is sufficient for API-key builds. Leave optional settings blank unless you are authorized to use the corresponding integration. Claude Code OAuth needs a build-specific configuration. It is unavailable when that setting is empty. Copilot access is unofficial and can fail or affect your account. Check service terms before using or distributing third-party integrations.
