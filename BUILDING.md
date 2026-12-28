# Building Psyche for iPhone and iPad

[CI workflow](.github/workflows/ios-build.yml)

This guide builds the device app, its Share and File Provider extensions and its widget. The app targets iOS 16.0, the widget targets 16.2, and iCloud Sync needs iOS 17. Use a Mac with Xcode 26 and a matching iOS SDK. The reference [build environment](https://github.com/54zhien/Psyche/actions/runs/51827976556) used Xcode 26.6 on macOS 26.

## Prepare a fresh checkout

Install full Xcode, launch it once to finish setup, and install Homebrew. Point the active developer directory at Xcode if necessary. Run these commands from a terminal on macOS.

```bash
git clone https://github.com/imnotzhien/Psyche.git
cd Psyche
xcodebuild -version
xcrun -f metal || xcodebuild -downloadComponent MetalToolchain
brew install meson ninja llvm lld libarchive pkg-config go
go version
bash scripts/prepare-ios.sh
```

The [Go module](deps/rclone-mobile/go.mod) requires Go 1.25.5 or later. The preparation script fetches the [pinned iSH checkout](deps/ish-arm64.rev) with its submodules and builds LAME, FFmpeg, iSH, the Alpine root filesystem and the Go XCFramework. It creates the provider configuration from the example only if absent. This requires network access and may take a while on a cold machine.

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

## Unsigned IPA

Official releases are intended for the App Store. [Historical IPAs and checksums](https://github.com/54zhien/Psyche/releases) remain available in the archived repository.

For a development build without a Mac, open [Actions](https://github.com/54zhien/psyche-test/actions/workflows/ios-build.yml) on a repository where you have permission to run workflows, such as your fork. Choose **Run workflow → Release** and enable **package_only** to skip the separate checks. Download the unsigned IPA from that run's artifacts before it expires. Check the commit and configuration, then [sign all four targets](#sign-for-a-device). Anyone with read access to the repository can download the artifact while it is available.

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

A TestFlight export uses a dedicated `ios-YY.MMDD.N-BUILD` or `ios-YY.MMDD.N-BUILD-rc.K` tag. Manually select **Release**, **package_only** and **testflight**. Signing requires authorization for that specific run and a tag-restricted `psyche-testflight` environment. Remove the temporary signing secrets once the job has received them, including on failure. The workflow returns only an encrypted IPA for local verification and upload. Keep the App Store Connect private key off the runner.

## Provider configuration

The public [template](src/ios/Configs/ProviderCustomization.xcconfig.example) is sufficient for API-key builds. Leave optional settings blank unless you are authorized to use the corresponding integration. Claude Code OAuth needs a build-specific configuration. It is unavailable when that setting is empty. Copilot access is unofficial and can fail or affect your account. Check service terms before using or distributing third-party integrations.
