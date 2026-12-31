// Build the offline design review from the same sources as the app. No network,
// Xcode, npm install or changes to the iOS target are needed.
'use strict'
const fs = require('node:fs')
const path = require('node:path')
const root = path.resolve(__dirname, '../..')
const read = file => fs.readFileSync(path.join(root, file), 'utf8').replace(/\r\n/g, '\n')
const local = file => read('design/PsycheUI/src/' + file)
const ios = file => read('src/ios/' + file)
const assets = path.join(root, 'src/ios/Assets.xcassets')
const png = file => 'data:image/png;base64,' + fs.readFileSync(path.join(assets, file)).toString('base64')
const ds = file => ios('Views/DesignSystem/' + file + '.swift')

// A snapshot, not a second authority. Only export literals and explicit aliases.
const colors = {}
for (const [, name, def] of ds('PsycheColors').split('enum PsycheColors {')[0].matchAll(/static let (\w+) = (.+)/g)) {
  const hex = Array.from(def.matchAll(/0x([0-9A-F]{6})/gi), m => '#' + m[1].toUpperCase())
  if (!hex.length) continue
  const alpha = key => Number(def.match(new RegExp(key + ': ([0-9.]+)'))?.[1] || 1)
  const pair = { light: hex[0], dark: hex[1] || hex[0] }
  if (def.includes('alpha:')) Object.assign(pair, { lightAlpha: alpha('alpha'), darkAlpha: alpha('alpha') })
  if (def.includes('Alpha')) Object.assign(pair, { lightAlpha: alpha('lightAlpha'), darkAlpha: alpha('darkAlpha') })
  colors[name] = pair
}
function numbers(src, name) {
  const body = src.split('enum ' + name + ' {')[1]?.split(/\n *\}/)[0]
  if (!body) throw Error('Missing Swift enum ' + name)
  return Object.fromEntries(Array.from(body.matchAll(/^ *static let (\w+)(?:: (?:CGFloat|Double))? = ([\d.]+) *$/gm),
    ([, key, value]) => [key, Number(value)]))
}
const metrics = ds('PsycheTokens')
const dimensions = {
  space: numbers(metrics, 'PsycheSpacing'),
  radius: numbers(metrics, 'PsycheRadius'),
  control: numbers(metrics, 'PsycheControlHeight'),
  settings: numbers(metrics, 'Settings'),
  home: numbers(ios('Views/ContentView/HomeBotListView.swift'), 'HomeDockMetrics'),
  icon: numbers(ds('PsycheIconMetrics'), 'PsycheIconMetrics'),
  bubble: numbers(ds('PsycheChatBubble'), 'BotBubbleMetrics'),
  prose: numbers(ds('PsycheTypography'), 'PsycheProseMetrics'),
  composer: numbers(ios('Views/Chat/AIChatView/Composer/ComposerSurface.swift'), 'PsycheComposerGeometry'),
}
const typography = Object.fromEntries(Array.from(ds('PsycheTypography').matchAll(/static let (\w+)(?:: Font)? = (\.|Font\.)(.+)/g),
  ([,key,prefix,value]) => [key, prefix + value]))
for (const [, alias, source] of ds('PsycheTypography').matchAll(/^ +static let (\w+) = (\w+)$/gm)) {
  if (typography[source]) typography[alias] = typography[source]
}
const motion = Object.fromEntries(Array.from(ds('PsycheMotion').matchAll(/static let (\w+) = Animation\.spring\(response: ([\d.]+), dampingFraction: ([\d.]+)(?:, blendDuration: ([\d.]+))?\)/g),
  ([,name,time,bounce,blend]) => [name,{ response: Number(time), dampingFraction: Number(bounce),
    ...(blend ? {blendDuration:Number(blend)} : {}) }]))
const colorAliases = Object.fromEntries(Array.from(ds('PsycheColors').split('enum PsycheColors {')[0]
  .matchAll(/static let (\w+) = (\w+) *$/gm), ([,key,target])=>[key,target]).filter(([,target])=>colors[target]))
const tokens = {
  name: 'Psyche UI', source: 'src/ios', units: { dimensions: 'pt', springResponse: 's', blendDuration:'s' },
  native: { colors, colorAliases, dimensions, typography, motion },
  proposal: JSON.parse(local('roles.json'))
}
for (const name of Object.values(tokens.proposal.colorRoles)) {
  if (!colors[name]) throw Error('Unknown color role ' + name)
}
const variables = ['light','dark'].map(scheme => {
  const declarations = Object.entries(colors).map(([key, color]) => {
    const alpha = color[scheme + 'Alpha'] ?? 1
    const suffix = alpha < 1 ? Math.round(255 * alpha).toString(16).padStart(2, '0') : ''
    return '--' + key + ':' + color[scheme] + suffix
  })
  for (const [name, value] of Object.entries(tokens.proposal.colorRoles)) declarations.push('--' + name + ':var(--' + value + ')')
  return '[data-scheme="' + scheme + '"]{' + declarations.join(';') + ';color-scheme:' + scheme + '}'
})
variables.push(':root{' + Object.entries(dimensions).flatMap(([group, items]) =>
  Object.entries(items).filter(([k]) => !k.includes('Fraction')).map(([key, value]) =>
    '--' + group + '-' + key + ':' + value + 'px')).join(';') + '}')

const icons = {}
for (const dir of fs.readdirSync(path.join(assets, 'PsycheIcons')).sort()) {
  if (!dir.endsWith('.imageset')) continue
  const basename = dir.replace('.imageset', '')
  const key = basename.replace(/^psyche_/, '')
  const source = ios('Assets.xcassets/PsycheIcons/' + dir + '/' + basename + '.svg')
  icons[key] = source.trim().replace(/#000000/gi, 'currentColor').replace(/\s+(?:width|height)="24"/g, '')
}
const providers = Object.fromEntries(['openAI','anthropic','deepSeek','gemini','qwen','moonshot'].map(id =>
  [id, png('ProviderBrand-' + id + '.imageset/mark.png')]))
const media = {
  logo: png('PsycheLaunchButterfly.imageset/PsycheLaunchButterfly@2x.png'),
  darkLogo: png('PsycheLaunchButterfly.imageset/PsycheLaunchButterflyDark@2x.png'),
  thinking: require('./effort.cjs')(ios, png),
  providers, icons
}

// Bundle the original procedural poses instead of redrawing approximations.
// These are the same factories and eye matrices used by poses.cjs.
const fromOlympus = name => read('scripts/bloub/olympus/' + name + '.cjs')
const flat = ios('Agent/Bots/BloubFlatCore.swift').match(/static let script = #"""([\s\S]*?)"""#/)[1]
const eyes = fromOlympus('poses').split('const flatEyes = ')[1].split('module.exports')[0]
const signature = fromOlympus('signature').replace('module.exports = ', 'const signatureFactory = ')
const engine = fromOlympus('poses-engine').replace('module.exports = ', 'const makePoses = ')
  .replace("require('./signature.cjs')", 'signatureFactory')
const portraits = ['const Olympus = (() => {', '/*', ios('Agent/Bots/Bloub-LICENSE.txt'), '*/',
  flat, 'const flatEyes = ' + eyes, signature, engine, 'return makePoses(PsycheFlat, flatEyes)', '})();'].join('\n')
const js = ['"use strict";', 'const assets = ' + JSON.stringify(media) + ';',
  'const tokens = ' + JSON.stringify(tokens) + ';', portraits,
  ...['art','effort','components','screens','library','inspector','workbench'].map(name => local(name + '.js'))].join('\n\n')
const css = [...variables, ...['workbench','components','screens','library'].map(name => local(name + '.css'))].join('\n')
const output = local('page.html').replaceAll('@@LOGO@@', media.logo)
  .replace('/* STYLES */', () => css).replace('/* SCRIPTS */', () => js.replace(/<\/script/gi, '<\\/script'))
fs.writeFileSync(path.join(__dirname, 'index.html'), output)
if (process.argv.includes('--preview')) {
  const dest = path.join(root, 'build/PsycheUI/Preview')
  fs.mkdirSync(dest, {recursive:true})
  const focused = output.replace('<html lang="zh-Hans"', '<html lang="zh-Hans" data-start="tab=library&amp;section=thinking"')
    .replace('<title>Psyche · 设计系统</title>', '<title>Psyche · 思考强度</title>')
  fs.writeFileSync(path.join(dest, 'Psyche-Thinking.html'), focused)
}
fs.writeFileSync(path.join(__dirname, 'tokens.json'), JSON.stringify(tokens, null, 2) + '\n')
console.log('Psyche UI · ' + Object.keys(colors).length + ' colors · ' + Object.keys(icons).length +
  ' icons · ' + Math.ceil(Buffer.byteLength(output) / 1024) + ' KiB offline')
