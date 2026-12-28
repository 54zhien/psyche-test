// Regenerate the checked-in launch assets after changing the AppIcon butterfly.
// Run with Node and @resvg/resvg-js 2.6.2. No build-time step.
const { Resvg } = require('@resvg/resvg-js');
const { mkdirSync, readFileSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');

const ios = join(__dirname, '../src/ios');
const catalog = join(ios, 'Assets.xcassets');
const icon = readFileSync(join(ios, 'Resources/AppIcon.icon/Assets/PsycheButterfly.png'));
const info = { author: 'xcode', version: 1 };
const appearances = [{ appearance: 'luminosity', value: 'dark' }];
const palettes = [
  { canvas: '#ffffff', gold: '#E5A000', light: '#F8BE09', flash: '#FFE255',
    outer: '#FFE08A', inner: '#FFBD28', strength: 0.15 },
  { canvas: '#141414', gold: '#FDD017', light: '#FFE054', flash: '#FFF7A5',
    outer: '#D48A00', inner: '#FFC629', strength: 0.115 }
];

function contents(folder, fields) {
  const path = join(catalog, folder);
  mkdirSync(path, { recursive: true });
  writeFileSync(join(path, 'Contents.json'), JSON.stringify({ ...fields, info }, null, 2) + '\n');
  return path;
}

function color(name, key) {
  const colors = palettes.map((palette, index) => {
    const [red, green, blue] = palette[key].slice(1).match(/../g).map(c => '0x' + c.toUpperCase());
    return {
      idiom: 'universal', ...(index ? { appearances } : {}),
      color: { 'color-space': 'srgb', components: { red, green, blue, alpha: '1.000' } }
    };
  });
  contents(name + '.colorset', { colors });
}

function render(w, h, scale, body) {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="' +
    w * scale + '" height="' + h * scale + '" viewBox="0 0 ' + w + ' ' + h + '">' + body + '</svg>';
  return new Resvg(svg, { font: { loadSystemFonts: false } }).render();
}

function imageSet(name, w, h, scales, artwork) {
  const images = [];
  const path = join(catalog, name + '.imageset');
  mkdirSync(path, { recursive: true });
  palettes.forEach((palette, variant) => {
    for (const scale of scales) {
      const filename = name + (variant ? 'Dark' : '') + '@' + scale + 'x.png';
      const image = render(w, h, scale, artwork(palette));
      writeFileSync(join(path, filename), image.asPng());
      images.push({ idiom: 'universal', filename, scale: scale + 'x', ...(variant ? { appearances } : {}) });
    }
  });
  contents(name + '.imageset', { images, properties: { 'template-rendering-intent': 'original' } });
}

// The same staggered grid supplies Interface Builder's still and the live dots.
// All samples and motion parameters are fixed before launch.
const pixels = render(400, 400, 1, '<image width="400" height="400" xlink:href="data:image/png;base64,' +
  icon.toString('base64') + '"/>').pixels;
let seed = 23271;
const random = () => ((seed = seed * 16807 % 2147483647) - 1) / 2147483646;
const dots = [];
for (let j = 0; j < 62; j++) {
  for (let i = 0; i < 66; i++) {
    const x = 49 + 4.67 * i + (j % 2) * 2.335;
    const y = 77 + 4.1 * j;
    const k = (Math.floor(y) * 400 + Math.floor(x)) * 4;
    if (pixels[k + 3] < 98) continue;
    const tone = (pixels[k] * .3 + pixels[k + 1] * .58 + pixels[k + 2] * .12) / 255;
    const opacity = .93 + .07 * random();
    const radius = .6 + .38 * (1 - tone) + .22 * random();
    // Coordinates are hundredths of a point, relative to the 136 × 112 image.
    const cx = Math.round((68 + (x - 200) * .44) * 100);
    const cy = Math.round((56 + (y - 200) * .44) * 100);
    dots.push([cx, cy, Math.round(200 * radius), Math.round(255 * opacity),
      Math.round(255 * random()), Math.round(255 * random()), Math.round(255 * random())]);
  }
}
const folder = contents('PsycheLaunchPoints.dataset', {
  data: [{ filename: 'Butterfly.bin', idiom: 'universal' }]
});
// Two little-endian coordinates, then radius, alpha, delay, angular scatter and tone.
const records = Buffer.alloc(9 * dots.length);
dots.forEach(([x, y, ...attrs], i) => {
  records.writeUInt16LE(x, i * 9);
  records.writeUInt16LE(y, i * 9 + 2);
  records.set(attrs, i * 9 + 4);
});
writeFileSync(join(folder, 'Butterfly.bin'), records);

color('PsycheLaunchBackground', 'canvas');
color('PsycheLaunchGold', 'gold');
color('PsycheLaunchLightGold', 'light');
color('PsycheLaunchFlash', 'flash');
imageSet('PsycheLaunchButterfly', 136, 112, [2, 3], p =>
  dots.map(([x, y, r, a, , , lift]) =>
    '<circle cx="' + x / 100 + '" cy="' + y / 100 + '" r="' + r / 200 + '" fill="' +
    (lift / 255 > .72 ? p.light : p.gold) + '" opacity="' + a / 255 + '"/>').join(''));
imageSet('PsycheLaunchHalo', 280, 264, [1], p =>
  '<defs>' + [p.outer, p.inner].map((ink, i) =>
    '<radialGradient id="glow' + i + '"><stop stop-color="' + ink + '" stop-opacity="' +
    p.strength + '"/><stop offset="1" stop-color="' + ink + '" stop-opacity="0"/></radialGradient>').join('') +
  '</defs><ellipse cx="140" cy="132" rx="139" ry="132" fill="url(#glow0)"/>' +
  '<ellipse cx="140" cy="132" rx="37" ry="79" fill="url(#glow1)"/>');
console.log('Psyche launch artwork: ' + dots.length + ' points');
