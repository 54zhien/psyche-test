#!/usr/bin/env python3
"""Build an offline iOS Settings bundle, or refresh the linked package notices."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "src/ios"
LICENSES = ROOT / "docs/licenses"
GO = ROOT / "deps/rclone-mobile"
SWIFT_PINS = IOS / "Psyche.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
GO_NAMES = {
    "github.com/rclone/rclone": "rclone",
    "github.com/tailscale/wireguard-go": "WireGuard Go",
    "gvisor.dev/gvisor": "gVisor",
    "tailscale.com": "Tailscale",
}


def read(path):
    return path.read_text(encoding="utf-8-sig").strip()


def notices(directory):
    names = r"^(?:LICEN[SC]ES?|COPYING|NOTICE|COPYRIGHT|PATENTS|UNLICENSE)(?:[.-]|$)"
    return [read(f) for f in sorted(directory.iterdir())
            if f.is_file() and re.match(names, f.name, re.I)]


def collect(checkouts):
    components, texts = [], {}

    def add(name, version, source, documents):
        if not documents or not all(documents):
            raise ValueError(f"No license text found for {name}")
        ids = [texts.setdefault(doc, len(texts)) for doc in documents]
        components.append(dict(name=name, version=version, source=source, texts=ids))

    # Package.resolved also contains dependencies for non-Apple platforms.
    project = read(IOS / "Psyche.xcodeproj/project.pbxproj")
    repos = {url.removesuffix(".git") for url in re.findall(r'repositoryURL = "([^"]+)"', project)}
    paths = {p.name.lower(): p for p in checkouts.iterdir() if p.is_dir()}
    for pin in json.loads(read(SWIFT_PINS))["pins"]:
        url = pin["location"].removesuffix(".git")
        if url not in repos:
            continue
        repos.remove(url)
        identity = pin["identity"]
        folder = paths[identity]
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=folder, text=True).strip()
        if revision != pin["state"]["revision"]:
            raise ValueError(f"Wrong checkout for {identity}")
        if identity == "swiftanthropic":
            # The pinned README advertises MIT. Its author published LICENSE later.
            continue
        docs = notices(folder)
        if identity == "swiftmath":
            fonts = folder / "Sources/SwiftMath/mathFonts.bundle"
            docs.extend(read(fonts / f) for f in ("LICENSE", "OFL.txt", "GUST-FONT-LICENSE.txt"))
        add(url.split("/")[-1], pin["state"]["version"], url, docs)
    if repos:
        raise ValueError(f"Missing package pins for {sorted(repos)}")

    env = dict(os.environ, GOOS="ios", GOARCH="arm64", CGO_ENABLED="1")
    cmd = ["go", "list", "-mod=readonly", "-deps", "-tags", "ts_omit_logtail,ts_omit_portmapper",
           "-f", "{{if .Module}}{{.Module.Path}}\t{{.Module.Version}}\t{{.Module.Dir}}{{end}}", "./librclone"]
    packages = subprocess.check_output(cmd, cwd=GO, env=env, text=True)
    for line in sorted(set(packages.splitlines()) - {""}):
        module, version, directory = line.split("\t")
        if not version:
            continue
        add(GO_NAMES.get(module, module), version, f"https://pkg.go.dev/{module}@{version}", notices(Path(directory)))
    data = {"components": components, "notices": list(texts)}
    (LICENSES / "Dependencies.json").write_bytes((json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode())


def components():
    for filename in ("Bundled.json", "Dependencies.json"):
        catalog = json.loads(read(LICENSES / filename))
        for entry in catalog["components"]:
            body = [entry.get("source", "")]
            for key in entry["texts"]:
                body.append(read(ROOT / key[1:]) if isinstance(key, str) and key.startswith("@")
                            else catalog["notices"][key])
            yield entry["name"], entry.get("version"), "\n\n".join(filter(None, body))


def group(title, body=None):
    row = dict(Type="PSGroupSpecifier", Title=title)
    if body:
        row["FooterText"] = body
    return row


def link(title, filename):
    return dict(Type="PSChildPaneSpecifier", Title=title, File=filename)


def write_bundle(dest):
    if dest.name != "Settings.bundle":
        raise ValueError("Expected a Settings.bundle destination")
    dest.mkdir(parents=True, exist_ok=True)

    def pane(name, rows):
        plist = dict(PreferenceSpecifiers=rows, StringsTable="Root")
        data = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
        (dest / (name + ".plist")).write_bytes(data)

    labels = json.loads(read(LICENSES / "Settings.json"))
    heading, title = labels["en"]
    pane("Root", [group(heading), link(title, "Licenses")])
    for language, values in labels.items():
        folder = dest / (language + ".lproj")
        folder.mkdir(exist_ok=True)
        table = dict(zip((heading, title), values))
        (folder / "Root.strings").write_bytes(plistlib.dumps(table, fmt=plistlib.FMT_BINARY))

    items = sorted(components(), key=lambda row: row[0].casefold())
    links = [group(title)]
    for index, (name, version, body) in enumerate(items):
        page = f"License{index:03d}"
        links.append(link(name, page))
        rows = []
        label = f"{name}  {version}" if version else name
        # Split long texts at paragraph boundaries for the Settings footer renderer.
        while len(body) > 2400:
            end = body.rfind("\n\n", 0, 2400)
            if end < 500:
                end = body.rfind("\n", 0, 2400)
            if end < 1:
                end = 2400
            rows.append(group(label, body[:end]))
            label, body = "", body[end:].lstrip("\n")
        if body:
            rows.append(group(label, body))
        pane(page, rows)
    pane("Licenses", links)
    for old in dest.glob("License[0-9]*.plist"):
        if old.stem[7:].isdigit() and int(old.stem[7:]) >= len(items):
            old.unlink()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--collect", type=Path, metavar="SWIFT_CHECKOUTS")
    mode.add_argument("--bundle", type=Path, metavar="SETTINGS_BUNDLE")
    args = parser.parse_args()
    if args.collect:
        collect(args.collect)
    else:
        write_bundle(args.bundle)
