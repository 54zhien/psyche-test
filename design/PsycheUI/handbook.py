"""Build the offline handbook. Requires Python 3.10+ and markdown-it-py 3."""
import base64
from html import escape
import json
from pathlib import Path
import re
from textwrap import dedent
from markdown_it import MarkdownIt

HERE = Path(__file__).resolve().parent
SOURCES = HERE / 'src'
IOS = HERE.parents[1] / 'src/ios'
SYSTEM = IOS / 'Views/DesignSystem'
CATALOG = SYSTEM / 'Catalog'


def read(path):
    return path.read_text(encoding='utf-8')


def chapters():
    md = MarkdownIt('commonmark', {'html': False}).enable('table')
    text = read(HERE / 'DesignSystem.md')
    groups = re.split(r'^## (\d+)　(.+)$', text, flags=re.M)
    preface = groups[0].split('**\n\n', 1)[-1]
    for start in range(1, len(groups), 3):
        number, title, body = groups[start:start + 3]
        lead = md.render(preface) if start == 1 else ''
        rendered = md.render(body).replace('<table>', '<div class="table"><table>').replace('</table>', '</table></div>')
        yield f'chapter-{number}', 'guide', number, title, f'{lead}{rendered}'


def components():
    index = read(CATALOG / 'PsycheCatalogIndex.swift').split('var info: CatalogDescription', 1)[1]
    groups = dict(re.findall(r'case (\w+) = "([^"]+)"', read(CATALOG / 'PsycheCatalogIndex.swift')))
    pattern = re.compile(r'case \.(\w+):\s*return \.init\(\.(\w+), \.\w+, "([^"]+)", "([^"]+)"'
                         r'(?:,\s*"([^"]+)"(?:,\s*"([^"]+)")?)?\)')
    examples = read(CATALOG / 'PsycheCatalogDestination.swift').split('var snippet: String?', 1)[1]
    snippets = {}
    for key, raw, multi, simple in re.findall(r'case \.(\w+):\s*return (?:#"(.*?)"#|"""(.*?)"""|"([^"\n]+)")', examples, re.S):
        snippets[key] = dedent(raw or multi or simple).strip()
    ordinal = 0
    paths = {}
    for path in sorted((SYSTEM / 'Components').glob('*.swift')) + sorted(SYSTEM.glob('*.swift')):
        for name in re.findall(r'(?:struct|enum|func) (psyche\w+|Psyche\w+)', read(path)):
            paths[name] = path.relative_to(SYSTEM).as_posix()
    for key, group, title, summary, symbols, aliases in pattern.findall(index):
        if group in ('rules', 'scene'):
            continue
        ordinal += 1
        if key not in snippets:
            raise ValueError(f'Missing SwiftUI snippet for {title}')
        files = sorted({paths[symbol] for symbol in symbols.split() if symbol in paths})
        tags = ''.join(f'<code>{escape(t)}</code>' for t in symbols.split())
        locations = ''.join(f'<li><code>{escape(path)}</code></li>' for path in files)
        if not files:
            locations = '<li>系统 SwiftUI 组件</li>'
        content = f'''<p class="intro">{escape(groups[group])} · {escape(summary)}</p>
            <div class="names">{tags}</div>
            <div class="codecard"><div class="codehead"><b>SwiftUI</b>
              <button type="button" data-example>复制片段</button></div>
              <pre><code>{escape(snippets[key])}</code></pre></div>
            <p class="note">将片段放在对应的页面中。绑定、模型和动作由调用页面提供。</p>
            <h3>实现位置</h3><p>从 <code>src/ios/Views/DesignSystem/</code> 进入</p>
            <ul class="paths">{locations}</ul><span hidden>{escape(aliases)}</span>'''
        yield f'example-{key}', 'code', f'{ordinal:02d}', title, content
    if set(snippets) != set(re.findall(r'case \.(\w+):\s*return \.init\(', index[:index.index('case .home:')])):
        raise ValueError('Review the component declarations and snippet mapping')
    if ordinal != len(snippets):
        raise ValueError('The SwiftUI directory metadata format changed')


def palette():
    values = json.loads(read(HERE / 'tokens.json'))['native']['colors']
    categories = [
        ('内容表面', ('bg',)), ('边界与分隔', ('border', 'separator')), ('文字与图标', ('text', 'icon')),
        ('操作与强调', ('glass', 'interactive', 'message', 'destructive')), ('状态与加载', ()),
    ]
    remaining = set(values)
    for i, (title, prefixes) in enumerate(categories, 1):
        body = '<p class="intro">左侧为浅色，右侧为深色。点按色值复制，八位色值的末两位表示透明度。</p>'
        for name, color in values.items():
            if name not in remaining or (prefixes and not name.startswith(prefixes)):
                continue
            remaining.remove(name)
            body += f'<div class="color"><code>{escape(name)}</code><div class="pair">'
            for mode, label in [('light', '浅色'), ('dark', '深色')]:
                alpha = color.get(mode + 'Alpha', 1)
                hex_value = color[mode] + (f'{round(alpha*255):02X}' if alpha < 1 else '')
                body += (f'<button class="{mode}" data-copy="{hex_value}" aria-label="复制{label}值 {hex_value}">'
                         f'<i style="background-color:{hex_value}"></i><span><small>{label}</small>{hex_value}</span></button>')
            body += '</div></div>'
        yield f'color-{i}', 'palette', f'{i:02d}', title, body


def build():
    items = [*chapters(), *components(), *palette()]
    links, articles = [], []
    for anchor, group, number, title, body in items:
        title = escape(title)
        name = {'guide': '设计准则', 'code': '组件用法', 'palette': '颜色'}[group]
        links.append(f'<a href="#{anchor}" data-group="{group}"><small>{number}</small>{title}</a>')
        articles.append(f'<article id="{anchor}" data-group="{group}"><div class="eyebrow">{name}  /  {number}</div>'
                        f'<h1 tabindex="-1">{title}</h1>{body}</article>')
    art = IOS / 'Assets.xcassets/PsycheButterfly.imageset/PsycheButterfly.png'
    image = 'data:image/png;base64,' + base64.b64encode(art.read_bytes()).decode('ascii')
    template = read(SOURCES / 'handbook.html')
    for key, value in [('LOGO', image), ('STYLE', read(SOURCES / 'handbook.css')),
                       ('NAV', '\n'.join(links)), ('CONTENT', '\n'.join(articles)),
                       ('SCRIPT', read(SOURCES / 'handbook.js'))]:
        template = template.replace('@@'+key+'@@', value)
    (HERE / 'DesignSystem.html').write_text(template, encoding='utf-8', newline='\n')
    print(f'DesignSystem.html · {len(items)} sections · {len(template.encode()) // 1024} KiB')


if __name__ == '__main__':
    build()
