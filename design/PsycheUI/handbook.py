"""Build the offline handbook. Requires Python 3.10+ and markdown-it-py 3."""
import base64
from html import escape
import json
from pathlib import Path
import re
from markdown_it import MarkdownIt

HERE = Path(__file__).resolve().parent
SOURCES = HERE / 'src'
IOS = HERE.parents[1] / 'src/ios'
SYSTEM = IOS / 'Views/DesignSystem'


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
    examples = {
        'Actions': ('操作按钮', 'PsycheActionButton("Save", busy: saving) { save() }'),
        'Feedback': ('状态和反馈', 'PsycheNotice(title: Text(errorMessage), tone: .error)'),
        'Fields': ('搜索框', 'PsycheSearchField(query: $query, onCommit: search)'),
        'Selection': ('筛选和分段', 'PsycheSegments(label: Text("Import Method"), options: ImportMode.allCases,\n'
                      '               selection: $importMode) { mode in Text(mode.rawValue) }'),
        'Structure': ('卡片和分隔线', 'PsycheCard {\n    header\n    PsycheRule()\n    details\n}'),
    }
    for ordinal, (key, (title, snippet)) in enumerate(examples.items(), 1):
        path = SYSTEM / 'Components' / f'Psyche{key}.swift'
        names = re.findall(r'^(?:struct|enum) (Psyche\w+)', read(path), re.M)
        if not names or not any(name in snippet for name in names):
            raise ValueError(f'Check component example for {path.name}')
        tags = ''.join(f'<code>{escape(name)}</code>' for name in names)
        content = f"""<div class="names">{tags}</div>
            <div class="codecard"><div class="codehead"><b>SwiftUI</b>
              <button type="button" data-example>复制片段</button></div>
              <pre><code>{escape(snippet)}</code></pre></div>
            <p class="note">绑定、模型和动作由调用页面提供。</p>
            <h3>实现位置</h3><p><code>{escape(path.relative_to(IOS).as_posix())}</code></p>"""
        yield f'example-{key.lower()}', 'code', f'{ordinal:02d}', title, content


def palette():
    values = json.loads(read(HERE / 'tokens.json'))['native']['colors']
    categories = [
        ('内容表面', ('bg', 'settingsCardFill', 'mediaBadgeScrim')), ('边界与分隔', ('border', 'separator', 'hairline', 'settingsDivider')), ('文字与图标', ('text', 'icon')),
        ('操作与强调', ('glass', 'interactive', 'message', 'destructive', 'roomAccent')), ('代码差异', ('diff',)), ('状态与加载', ()),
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
