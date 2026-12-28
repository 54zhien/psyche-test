#!/usr/bin/env python3
"""Finish an unsigned xtool IPA with Psyche's matching compiled Icon Composer catalog.

Usage: python3 scripts/package-xtool-icon.py staged.ipa reference.ipa output.ipa REF
REF is the git revision of the reference artwork. The reference must contain
the same app artwork and launch resources. A previously verified layered IPA
can be reused when building code-only changes. Never replace an existing IPA.
"""
import argparse
from copy import copy
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
APP = "Payload/Psyche.app/"
ICONS = ("CFBundleIcons", "CFBundleIcons~ipad")
PNGS = ("AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_catalog(catalog, metadata, source):
    # The PNG fallbacks alone are insufficient. Require all three compiled
    # appearances and both layers of Psyche's original Icon Composer artwork.
    require(catalog.startswith(b"BOMStore") and catalog.count(b"AppIcon.iconstack") >= 3,
            "A compiled, layered Psyche AppIcon is required")
    for marker in ("UIAppearanceLight", "UIAppearanceDark", "ISAppearanceTintable",
                   "AppIcon_Assets/PsycheButterfly", "AppIcon_Assets/PsycheGoldenGlow"):
        require(marker.encode() in catalog, f"Missing icon resource {marker}")
    # The icon shares Assets.car with the entire app, including the launch screen.
    assets = ROOT / "src/ios/Assets.xcassets"
    for item in assets.rglob("*"):
        if item.suffix in (".imageset", ".colorset", ".dataset"):
            require(item.stem.encode() in catalog, f"Missing catalog asset {item.stem}")
    launch = metadata.get("UILaunchScreen", {}).get("UIImageName")
    if launch:
        require(launch.encode() in catalog, f"Missing launch image {launch}")
    for name in ("PsycheLaunchPoints", "OlympusMotion"):
        path = APP + name + ".bin"
        if path in source.namelist():
            require(source.read(path) in catalog, f"Stale catalog data for {name}")


def package(args):
    # Do not silently import old artwork, even if the asset names are unchanged.
    subprocess.run(["git", "diff", "--quiet", "--exit-code", args.revision, "--",
                    "src/ios/Resources/AppIcon.icon", "src/ios/Assets.xcassets",
                    "scripts/build_launch_art.cjs"], cwd=ROOT, check=True)
    require(not args.output.exists(), f"Already exists: {args.output}")
    with ZipFile(args.source) as src, ZipFile(args.reference) as ref:
        names = set(src.namelist())
        reference = set(ref.namelist())
        require(len(names) == len(src.infolist()), "Duplicate entries in the source IPA")
        require(len(reference) == len(ref.infolist()), "Duplicate entries in the reference archive")
        require(not any(n.startswith(APP + "_CodeSignature/") for n in names)
                and APP + "embedded.mobileprovision" not in names, "Package before signing")
        info = plistlib.loads(src.read(APP + "Info.plist"))
        native = plistlib.loads(ref.read(APP + "Info.plist"))
        require(info["CFBundleIdentifier"] == native["CFBundleIdentifier"] == "com.imzhien.psyche",
                "Both archives must belong to Psyche")
        catalog = ref.read(APP + "Assets.car")
        validate_catalog(catalog, info, src)
        # A previous xtool package also has loose artwork. Check it against
        # this build before reusing the corresponding compiled catalog.
        for path in reference:
            if path.startswith(APP + "PsycheGlyphs/") and path.endswith(".png"):
                require(path in names and src.read(path) == ref.read(path), f"Stale artwork {path}")
        for key in ICONS:
            primary = native[key]["CFBundlePrimaryIcon"]
            require(primary.get("CFBundleIconName") == "AppIcon" and primary.get("CFBundleIconFiles"),
                    f"Invalid icon declaration in {key}")
            info[key] = native[key]
        for key in ("CFBundleIconName", "CFBundleIconFile", "CFBundleIconFiles"):
            info.pop(key, None)
        replacements = {APP + "Assets.car": catalog,
                        APP + "Info.plist": plistlib.dumps(info, fmt=plistlib.FMT_BINARY)}
        for image in PNGS:
            path = APP + image
            data = ref.read(path)
            require(path not in names or src.read(path) == data, f"Mismatched fallback {image}")
            replacements[path] = data
        with tempfile.TemporaryDirectory(dir=args.output.parent) as folder:
            temp = Path(folder) / args.output.name
            with ZipFile(temp, "w", compression=ZIP_DEFLATED) as dst:
                for entry in src.infolist():
                    if entry.filename in replacements:
                        continue
                    with src.open(entry) as inp, dst.open(copy(entry), "w") as out:
                        shutil.copyfileobj(inp, out)
                for path, data in replacements.items():
                    entry = copy(src.getinfo(path) if path in names else ref.getinfo(path))
                    dst.writestr(entry, data)
            with ZipFile(temp) as result:
                require(result.testzip() is None, "Corrupt IPA")
                require(result.read(APP + "Assets.car") == catalog, "Catalog was not preserved")
                require(plistlib.loads(result.read(APP + "Info.plist")) == info, "Invalid Info.plist")
            with temp.open("rb") as inp, args.output.open("xb") as out:
                shutil.copyfileobj(inp, out)
    print(f"Packaged {args.output} with Psyche's layered AppIcon")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("source", "reference", "output"):
        parser.add_argument(name, type=Path)
    parser.add_argument("revision", help="git revision matching the compiled reference artwork")
    package(parser.parse_args())
