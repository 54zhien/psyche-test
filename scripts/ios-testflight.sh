#!/bin/bash
# Only run in a clean, tag-restricted GitHub-hosted macOS signing job.
# The App Store Connect API private key never enters this workflow.
set -euo pipefail
umask 077

[[ "$GITHUB_ACTIONS" == true && "$GITHUB_REF_TYPE" == tag && "$RUNNER_OS" == macOS ]]
[[ "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]
archive_args=(-configuration Release)
PSYCHE_DISTRIBUTION="${PSYCHE_DISTRIBUTION:-testflight}"
case "$PSYCHE_DISTRIBUTION" in
  testflight)
    echo "Distribution channel: TestFlight (enhanced Apple Music enabled for internal and external testing)"
    archive_args+=(-xcconfig "$PWD/src/ios/Configs/TestFlightMusic.xcconfig")
    ;;
  appstore)
    echo "Distribution channel: App Store (public Apple Music APIs only)"
    ;;
  *) echo "Invalid distribution channel: $PSYCHE_DISTRIBUTION"; exit 1 ;;
esac
# Numeric WebKit navigation policies leave no private symbol in the binary.
# Check the Swift sources before signing for both distribution channels.
python3 -I - <<'WEBKIT'
from pathlib import Path
import re

private_policy = re.compile(
    r"\bWKNavigationActionPolicy(?:\s*\.\s*init)?\s*\(\s*rawValue\s*:|"
    r"\.\s*allow\s*\.\s*rawValue\s*\+"
)
# Swift block comments nest. Skip quoted strings as a unit so a URL's
# double slash cannot hide a policy later on the same line.
token = re.compile(r'//[^\n]*|/\*|"(?:\\.|[^"\\\n])*"')
block = re.compile(r"/\*|\*/")

def without_comments(source):
    parts = []
    pos = depth = 0
    while match := (block if depth else token).search(source, pos):
        if not depth:
            parts.append(source[pos:match.start()])
            if match[0].startswith('"'):
                parts.append(match[0])
        if match[0] == "/*":
            depth += 1
        elif match[0] == "*/":
            depth -= 1
        pos = match.end()
    if not depth:
        parts.append(source[pos:])
    return " ".join(parts)

for path in Path("src/ios").rglob("*.swift"):
    source = path.read_text(encoding="utf-8")
    if "rawValue" in source and private_policy.search(without_comments(source)):
        raise SystemExit(f"Private WebKit navigation policy in {path}")
WEBKIT
python3 -I scripts/gen_ps_music_secrets.py --check
tmp="$(mktemp -d "$RUNNER_TEMP/psyche-export.XXXXXXXX")"
keychain="$tmp/distribution.keychain-db"
cleanup() {
  set +e
  security delete-keychain "$keychain" >/dev/null 2>&1
  if [[ -f "$tmp/installed" ]]; then
    while IFS= read -r path; do rm -f -- "$path"; done < "$tmp/installed"
  fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT

# The sealed ZIP includes just this release's profiles, a password-protected
# distribution identity, its scope, and the owner's public return certificate.
# macOS supplies CryptoKit, so no package installer runs with secrets.
export PSYCHE_SIGNING_DIR="$tmp"
/usr/bin/xcrun swift - <<'SWIFT'
import CryptoKit
import Foundation

let env = ProcessInfo.processInfo.environment
guard let directory = env["PSYCHE_SIGNING_DIR"],
      let data = Data(base64Encoded: env["PSYCHE_SIGNING_BUNDLE"] ?? ""), data.count > 28,
      let bytes = Data(base64Encoded: env["PSYCHE_SIGNING_PASSWORD"] ?? ""), bytes.count == 32
else { fatalError("Missing signing bundle or key") }
let archive = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: bytes))
try archive.write(to: URL(fileURLWithPath: directory).appendingPathComponent("identity.zip"))
SWIFT
unset PSYCHE_SIGNING_BUNDLE
password="$PSYCHE_SIGNING_PASSWORD"
unset PSYCHE_SIGNING_PASSWORD
python3 -I - "$tmp" "$PSYCHE_DISTRIBUTION" <<'PY'
from pathlib import Path
import json, os, plistlib, re, subprocess, sys, zipfile

tmp = Path(sys.argv[1])
distribution = sys.argv[2]
if distribution not in ("testflight", "appstore"):
    sys.exit("Invalid distribution channel")
app = "com.imzhien.psyche"
targets = [app, app + ".FileProvider", app + ".ShareExtension", app + ".AgentWidget"]
profiles = {}
folder = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
folder.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(tmp / "identity.zip") as bundle, (tmp / "installed").open("x") as installed:
    scope = json.loads(bundle.read("constraints.json"))
    for field in ("GITHUB_REPOSITORY", "GITHUB_REF", "GITHUB_SHA", "GITHUB_RUN_ID"):
        if scope[field] != os.environ[field]:
            sys.exit("Signing authorization does not cover this release")
    team = scope["team"]
    assert re.fullmatch(r"[A-Z0-9]{10}", team)
    for name in ("distribution.p12", "recipient.pem"):
        (tmp / name).write_bytes(bundle.read(name))
    for bid in targets:
        source = tmp / (bid + ".mobileprovision")
        source.write_bytes(bundle.read(source.name))
        decoded = subprocess.check_output(["security", "cms", "-D", "-i", source])
        p = plistlib.loads(decoded)
        e = p["Entitlements"]
        assert e["application-identifier"] == team + "." + bid
        assert not e.get("get-task-allow") and e["beta-reports-active"]
        assert "group." + app in e["com.apple.security.application-groups"]
        assert re.fullmatch(r"[a-fA-F0-9-]{36}", p["UUID"])
        assert re.fullmatch(r"[A-Za-z0-9 ._-]+", p["Name"])
        profiles[bid] = p["Name"]
        profile = folder / (p["UUID"] + ".mobileprovision")
        with profile.open("xb") as f:
            print(profile, file=installed, flush=True)
            f.write(source.read_bytes())

# Provision only the four Release targets. Global overrides would also sign
# third-party SwiftPM targets with the host application's provisioning profile.
ios = Path("src/ios")
pbx = ios / "Psyche.xcodeproj/project.pbxproj"
changed = set()

def assign(match):
    block = match.group()
    bid_match = re.search(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", block)
    if not bid_match or bid_match[1] not in profiles:
        return block
    bid = bid_match[1]
    assert "CODE_SIGN_ENTITLEMENTS = " in block
    assert 'DEVELOPMENT_TEAM = "";' in block and "CODE_SIGN_STYLE = Automatic;" in block
    changed.add(bid)
    block = block.replace('DEVELOPMENT_TEAM = "";', f"DEVELOPMENT_TEAM = {team};")
    return block.replace("CODE_SIGN_STYLE = Automatic;", "CODE_SIGN_STYLE = Manual;\n"
                         '\t\t\t\tCODE_SIGN_IDENTITY = "Apple Distribution";\n'
                         f'\t\t\t\tPROVISIONING_PROFILE_SPECIFIER = "{profiles[bid]}";')

content = re.sub(r"(?ms)^\t{3}buildSettings = \{.*?^\t{3}\};\s*name = (?:Debug|Release);",
                 lambda m: assign(m) if m.group().endswith("name = Release;") else m.group(), pbx.read_text())
assert changed == set(targets), "Release target/profile mismatch"
pbx.write_text(content)
entitlements = ios / "Psyche.entitlements"
e = plistlib.loads(entitlements.read_bytes())
e["aps-environment"] = "production"
e["com.apple.developer.icloud-container-environment"] = "Production"
entitlements.write_bytes(plistlib.dumps(e))
# Let the account holder answer the export questionnaire for this binary.
# The unsigned project's existing exemption must not silently answer it.
info_path = ios / "Info.plist"
info = plistlib.loads(info_path.read_bytes())
info.pop("ITSAppUsesNonExemptEncryption", None)
info_path.write_bytes(plistlib.dumps(info))
options = dict(method="app-store-connect", destination="export", teamID=team, signingStyle="manual",
               signingCertificate="Apple Distribution", provisioningProfiles=profiles,
               manageAppVersionAndBuildNumber=False, stripSwiftSymbols=True, uploadSymbols=True)
if distribution == "testflight":
    print("Export scope: TestFlight (internal and external testing)")
else:
    print("Export scope: App Store")
(tmp / "ExportOptions.plist").write_bytes(plistlib.dumps(options))
PY

keychain_password="$(openssl rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 10800 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"
security import "$tmp/distribution.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
unset password
rm -f "$tmp/distribution.p12" "$tmp/identity.zip"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
unset keychain_password PSYCHE_SIGNING_DIR
security find-identity -v -p codesigning "$keychain" | grep -q 'Apple Distribution'

# Keep full distribution logs and unencrypted products on the ephemeral VM.
run_xcode() {
  local phase="$1"
  shift
  echo "Starting $phase"
  if ! xcodebuild "$phase" "$@" >"$tmp/$phase.log" 2>&1; then
    grep -Ei 'error:|fatal error|failed with exit code|^error |^The following build commands failed|^xcodebuild:' "$tmp/$phase.log" | cut -c1-450 | tail -n 60 || true
    tail -n 8 "$tmp/$phase.log" | cut -c1-350
    return 1
  fi
  echo "Completed $phase"
}
run_xcode archive \
  -project src/ios/Psyche.xcodeproj -scheme Psyche "${archive_args[@]}" \
  -destination 'generic/platform=iOS' -archivePath "$tmp/Psyche.xcarchive" \
  -derivedDataPath build/DerivedData -clonedSourcePackagesDirPath build/SourcePackages \
  -onlyUsePackageVersionsFromResolvedFile \
  CLANG_ENABLE_CODE_COVERAGE=NO GCC_GENERATE_TEST_COVERAGE_FILES=NO GCC_INSTRUMENT_PROGRAM_FLOW_ARCS=NO
run_xcode -exportArchive -archivePath "$tmp/Psyche.xcarchive" \
  -exportOptionsPlist "$tmp/ExportOptions.plist" -exportPath "$tmp/export"

ipa="$tmp/export/Psyche.ipa"
test -s "$ipa"
ditto -x -k "$ipa" "$tmp/inspect"
app="$tmp/inspect/Payload/Psyche.app"
codesign --verify --deep --strict "$app"
python3 -I - "$tmp" "$app" "$PSYCHE_DISTRIBUTION" <<'PY'
from pathlib import Path
import plistlib, subprocess, sys

tmp, app = map(Path, sys.argv[1:3])
distribution = sys.argv[3]
if distribution not in ("testflight", "appstore"):
    sys.exit("Invalid distribution channel")
enhanced_music = distribution == "testflight"
options = plistlib.loads((tmp / "ExportOptions.plist").read_bytes())
version = subprocess.check_output(["python3", "scripts/ios-calver.py"], text=True).strip()
build = subprocess.check_output(["python3", "scripts/ios-calver.py", "--build"], text=True).strip()
settings = app / "Settings.bundle"
for panel in ("Root", "Licenses"):
    rows = plistlib.loads((settings / (panel + ".plist")).read_bytes())["PreferenceSpecifiers"]
    children = [row["File"] for row in rows if row["Type"] == "PSChildPaneSpecifier"]
    assert children and all((settings / (name + ".plist")).is_file() for name in children)
print(f"Included {len(children)} offline license pages")
found = []
for path in [app, *sorted((app / "PlugIns").glob("*.appex"))]:
    info = plistlib.loads((path / "Info.plist").read_bytes())
    bid = info["CFBundleIdentifier"]
    assert (info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (version, build)
    e = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", path], stderr=subprocess.DEVNULL))
    assert e["application-identifier"] == options["teamID"] + "." + bid
    assert not e.get("get-task-allow") and e.get("beta-reports-active")
    assert "group.com.imzhien.psyche" in e["com.apple.security.application-groups"]
    if path == app:
        assert e["aps-environment"] == "production"
        assert e["com.apple.developer.icloud-container-environment"] == "Production"
        assert info["NSAppleMusicUsageDescription"] and info["NSPhotoLibraryUsageDescription"]
        binary = (app / info["CFBundleExecutable"]).read_bytes()
        for marker in (b"remove_rebuild_playlists", b"Psyche.Music.LocalChanges"):
            assert (marker in binary) == enhanced_music, "Apple Music configuration mismatch"
        sys.dont_write_bytecode = True
        sys.path.insert(0, str(Path.cwd() / "scripts"))
        import gen_ps_music_secrets as music_secrets
        leaks = music_secrets.binary_leaks(binary)
        assert not leaks, "Private Music identifiers found in binary: " + ", ".join(leaks)
        print("Verified Apple Music mode:", "enhanced (encrypted runtime lookup)" if enhanced_music else "public")
    found.append(bid)
    print(f"Signed {bid} {version}({build})")
assert sorted(found) == sorted(options["provisioningProfiles"])
PY
out_dir="build/TestFlight"
if [[ "$PSYCHE_DISTRIBUTION" == "appstore" ]]; then
  out_dir="build/AppStore"
fi
mkdir -p "$out_dir"
/usr/bin/openssl smime -encrypt -binary -aes256 -outform DER -in "$ipa" \
  -out "$out_dir/Psyche.p7m" "$tmp/recipient.pem"
echo "IPA SHA-256 $(shasum -a 256 "$ipa" | awk '{print $1}')"
