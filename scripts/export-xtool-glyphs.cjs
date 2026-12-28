// Run with @resvg/resvg-js 2.6.2, as for build_launch_art.cjs.
// node scripts/export-xtool-glyphs.cjs <staging directory>
// Copy PsycheGlyphs into the app bundle and its psyche_* images into AgentWidgetExtension.
// Only xtool needs the standalone images. Xcode uses Assets.car.
// Before signing an xtool build, run scripts/package-xtool-icon.py with a
// matching compiled catalog. Loose PNGs cannot carry the layered app icon.
const { Resvg } = require('@resvg/resvg-js');
const { mkdirSync, readFileSync, readdirSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');

if (!process.argv[2]) throw new Error('Expected a staging directory');
const catalog = join(__dirname, '../src/ios/Assets.xcassets');
const output = join(process.argv[2], 'PsycheGlyphs');
mkdirSync(output, { recursive: true });
const names = new Set();
for (const group of ['PsycheIcons', 'FileTypeIcons', '']) {
  const directory = join(catalog, group);
  for (const entry of readdirSync(directory).sort()) {
    if (!entry.endsWith('.imageset')) continue;
    const name = entry.slice(0, -'.imageset'.length);
    const path = join(directory, entry);
    const { images } = JSON.parse(readFileSync(join(path, 'Contents.json'), 'utf8'));
    const variants = new Map();
    for (const image of images) {
      if (!image.filename) continue;
      const dark = image.appearances?.some(a => a.appearance === 'luminosity' && a.value === 'dark');
      const key = name + (dark ? '-dark' : '');
      const rank = parseInt(image.scale || '1x', 10);
      if (rank === variants.get(key)?.rank) throw new Error('Ambiguous asset ' + key);
      if (rank > (variants.get(key)?.rank || 0)) variants.set(key, { rank, filename: image.filename });
    }
    if (!variants.has(name)) throw new Error('Missing default artwork for ' + name);
    for (const [key, { filename }] of variants) {
      if (names.has(key)) throw new Error('Duplicate asset ' + key);
      names.add(key);
      const source = readFileSync(join(path, filename));
      writeFileSync(join(output, key + '@3x.png'), exportPNG(filename, source));
    }
  }
}
console.log('Exported', names.size, 'catalog originals to', output);

function exportPNG(filename, source) {
  if (filename.endsWith('.svg')) {
    const rendered = new Resvg(source, {
      fitTo: { mode: 'width', value: 72 }, font: { loadSystemFonts: false }
    }).render();
    if (rendered.height !== 72 || !rendered.pixels.some((value, i) => i % 4 === 3 && value > 0)) {
      throw new Error('Invalid 24pt glyph ' + filename);
    }
    return rendered.asPng();
  }
  if (filename.endsWith('.png')) return source;
  throw new Error('Unknown artwork format for ' + filename);
}
