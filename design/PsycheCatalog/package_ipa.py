"""Package an unsigned xtool device build using Psyche's existing loose-asset lookups."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
from zipfile import ZipFile, ZIP_DEFLATED, ZipInfo

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DEFAULT_APP = HERE / 'xtool/PsycheCatalog.app'
DEFAULT_OUTPUT = ROOT / 'build/PsycheCatalog/PsycheCatalog-unsigned.ipa'
ASSETS = ROOT / 'src/ios/Assets.xcassets'
PREFIX = 'Payload/PsycheCatalog.app/'


def variants(folder):
    records = json.loads((folder / 'Contents.json').read_text(encoding='utf-8'))['images']
    best = {}
    for image in records:
        if not image.get('filename'):
            continue
        dark = any(x.get('appearance') == 'luminosity' and x.get('value') == 'dark'
                   for x in image.get('appearances', ()))
        name = folder.stem + ('-dark' if dark else '')
        rank = int(image.get('scale', '1x').rstrip('x'))
        if name in best and best[name][0] == rank:
            raise ValueError(f'Ambiguous catalog rendition for {name}')
        if name not in best or best[name][0] < rank:
            best[name] = (rank, folder / image['filename'])
    if folder.stem not in best:
        raise ValueError(f'Missing default artwork for {folder.stem}')
    return [(name, item[1]) for name, item in sorted(best.items())]


def originals():
    converter = shutil.which('rsvg-convert')
    if not converter:
        raise SystemExit('Install librsvg2-bin in the build environment to export the vector glyphs.')
    # Match scripts/export-xtool-glyphs.cjs. Do not include unrelated app resources.
    inputs = sorted((ASSETS / 'PsycheIcons').glob('*.imageset'))
    inputs += sorted((ASSETS / 'FileTypeIcons').glob('*.imageset'))
    inputs += [ASSETS / 'PsycheButterfly.imageset', ASSETS / 'PsycheAppIconPreview.imageset',
               ASSETS / 'ThinkingMarble.imageset']
    for folder in inputs:
        for name, source in variants(folder):
            if source.suffix == '.svg':
                data = subprocess.check_output([converter, '--width=72', '--format=png', str(source)])
            elif source.suffix == '.png':
                data = source.read_bytes()
            else:
                raise ValueError(f'Unsupported artwork {source}')
            if data[:8] != b'\x89PNG\r\n\x1a\n':
                raise ValueError(f'Invalid PNG for {source}')
            yield 'PsycheGlyphs/' + name + '@3x.png', data


def pack(app, target):
    manifest = plistlib.loads((app / 'Info.plist').read_bytes())
    executable = manifest['CFBundleExecutable']
    if manifest['CFBundleIdentifier'] != 'com.imzhien.psyche.catalog' or executable != 'PsycheCatalog':
        raise ValueError('The input is not the standalone PsycheCatalog target')
    if manifest['DTPlatformName'] != 'iphoneos' or (app / 'embedded.mobileprovision').exists():
        raise ValueError('Pass an unsigned iOS device build')
    binary = (app / executable).read_bytes()
    if struct.unpack_from('<II', binary) != (0xfeedfacf, 0x0100000c):
        raise ValueError('An arm64 Mach-O executable is required')

    motion = (ASSETS / 'OlympusMotion.dataset/OlympusMotion.bin').read_bytes()
    base, = struct.unpack_from('<I', motion)
    people = json.loads(motion[4:base])['catalog']
    clips = [clip for entry in people.values() for clip in entry['clips'].values()]
    if not clips or any(c['start'] < 0 or c['length'] <= 0 or
                        base + c['start'] + c['length'] > len(motion) for c in clips):
        raise ValueError('Incomplete OlympusMotion resource')

    files = {}
    for source in sorted(app.rglob('*')):
        rel = source.relative_to(app)
        if not source.is_file() or rel.parts[0] in {'_CodeSignature', 'PsycheGlyphs'}:
            continue
        files[rel.as_posix()] = source.read_bytes()
    files['OlympusMotion.bin'] = motion
    for name, data in originals():
        if name in files:
            raise ValueError(f'Duplicate resource {name}')
        files[name] = data
    for name in ('Assets.car', 'Bloub-LICENSE.txt', 'zh-Hans.lproj/Localizable.strings',
                 'CatalogIcon60x60@3x.png', 'PsycheGlyphs/PsycheButterfly@3x.png',
                 'PsycheGlyphs/ThinkingMarble@3x.png'):
        if not files.get(name):
            raise ValueError(f'Missing package resource {name}')

    target.parent.mkdir(parents=True, exist_ok=True)
    staging = target.with_suffix('.ipa.part')
    with ZipFile(staging, 'w') as archive:
        for name, data in sorted(files.items()):
            entry = ZipInfo(PREFIX + name)
            entry.create_system = 3
            entry.compress_type = ZIP_DEFLATED
            entry.external_attr = (0o100755 if name == executable else 0o100644) << 16
            archive.writestr(entry, data)
    with ZipFile(staging) as archive:
        for name, data in files.items():
            if archive.read(PREFIX + name) != data:
                raise ValueError('Archive content differs: ' + name)
    staging.replace(target)
    print(f'{len(files)} files, {sum(k.startswith("PsycheGlyphs/") for k in files)} artwork renditions, '
          f'{len(people)} characters, {len(clips)} clips')
    print(f'{target}  {target.stat().st_size:,} bytes')
    print('SHA256', sha256(target.read_bytes()).hexdigest())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=DEFAULT_APP)
    parser.add_argument('--output', type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    pack(args.app.resolve(), args.output.resolve())
