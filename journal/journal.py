"""Render a static product journal. Only public GitHub IDs, dates and tags leave the build."""
from datetime import date
from html import escape, unescape
import json
from pathlib import Path
import re
import sys
from urllib.parse import quote
from subprocess import SubprocessError, check_output
from xml.etree import ElementTree

source = Path(__file__).parent
data = json.loads((source / 'journal.json').read_text())
repo = data['repo']
brand = data['brand']
base = 'https://' + data['host']
github = 'https://github.com/' + repo
languages = data['languages']


# The header and footer are files of this site; operations/api/vendor_shell.py updates them.
RELEASE = json.loads((source.parent / 'site/shell/source.json').read_text())['release']
ASSETS = f'/shell/dist/footer/{RELEASE}'
NAVIGATOR = f'/shell/dist/navigator/{RELEASE}'
CHROME = ''.join(
    f'<link rel="stylesheet" href="{base}/re8ch-{part}.css">'
    f'<script defer src="{base}/re8ch-{part}.js"></script>'
    for part, base in (('navigator', NAVIGATOR), ('footer', ASSETS))
)


def components(html, lang, home):
    product = re.search(r'<re8ch-navigator\s[^>]*?\bproduct="([^"]+)"', html)[1]
    options = re.search(r"""language-options=(['"])(.*?)\1""", html)[2]
    names = {item['value']: item['label'] for item in json.loads(unescape(options))}
    paths = [{'value': code, 'label': names.get(code, code), 'href': f'/updates/{code}/'}
             for code in languages]
    opts = escape(json.dumps(paths, ensure_ascii=False))
    attrs = f'locale="{lang}" language-mode="available" language-options="{opts}"'
    links = escape(json.dumps([{'label': brand, 'href': home}, {'label': 'GitHub', 'href': github}]))
    nav = (f'<re8ch-navigator product="{product}" home-href="{home}" links="{links}" '
           f'{attrs}></re8ch-navigator>')
    footer = f'<re8ch-footer active-product="{product}" {attrs}></re8ch-footer>'
    return nav, footer


def with_footer(html, lang, footer):
    if '<re8ch-footer ' in html:
        return html
    options = re.search(r"""language-options=(['"])(.*?)\1""", html)[2]
    original = escape(unescape(options))
    footer = re.sub(r'language-options="[^"]*"', lambda _: f'language-options="{original}"', footer)
    assets = (f'<link rel="stylesheet" href="{ASSETS}/re8ch-footer.css">'
              f'<script defer src="{ASSETS}/re8ch-footer.js"></script>')
    page = html.replace('</head>', assets + '</head>', 1).replace('</body>', footer + '</body>', 1)
    if page.count('<re8ch-footer ') != 1 or page.count('re8ch-footer.js') != 1:
        raise ValueError(f'Invalid product footer in {lang}')
    return page


def with_inquiry(html, link):
    # The page's own first paragraph is its tagline (site/exhibit/stage.js shows it in the
    # hero), so the sales link goes after the page content, never between </h1> and it.
    if '</main>' not in html:
        raise ValueError('Page has no main content')
    return html.replace('</main>', f'<p class="inquiry">{link}</p></main>', 1)


def recovery(root, nav, footer, home):
    head = ('<!doctype html><html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<meta name="robots" content="noindex">'
            '<link rel="stylesheet" href="/updates/journal.css">' + CHROME)
    missing = (head + f'<title>404 · {brand}</title></head><body>{nav}<main class="reading">'
               '<h1>404</h1><p>Page not found · <span lang="zh-CN">此页面不存在或已迁移</span></p>'
               f'<p><a href="{home}">{brand} · Home</a> · <a href="/zh-CN/">中文首页</a></p>'
               '<p><a href="/updates/en/">Development journal</a> · '
               f'<a href="/updates/zh-CN/">开发日志</a></p></main>{footer}</body></html>')
    (root/'404.html').write_text(missing)
    # GitHub Pages serves the English home at / and has no server redirect rules.
    if home == '/':
        (root/'en').mkdir(exist_ok=True)
        (root/'en/index.html').write_text(
            f'<!doctype html><html lang="en"><title>{brand}</title>'
            f'<link rel="canonical" href="{base}/"><meta http-equiv="refresh" content="0;url=/">'
            f'<a href="/">{brand}</a></html>')


def fetch(kind):
    for page in range(1, 101):
        url = f'https://api.github.com/repos/{repo}/{kind}?per_page=100&page={page}'
        payload = check_output(['curl', '-fsS', '--retry', '2', '--max-time', '20', url], timeout=70)
        rows = json.loads(payload)
        yield from rows
        if len(rows) < 100:
            return
    raise ValueError('Refresh the checked-in snapshot before exceeding the page limit')


def records(refresh):
    commits = {sha: day for day, sha in data['commits']}
    releases = {tag: day for day, tag in data['releases']}
    if refresh:
        try:
            extra = {}
            for row in fetch('commits'):
                sha = row['sha']
                if sha in commits:
                    break
                if not re.fullmatch('[0-9a-f]{40}', sha):
                    raise ValueError('Invalid commit identifier')
                extra[sha] = date.fromisoformat(row['commit']['committer']['date'][:10]).isoformat()
            published = {}
            for row in fetch('releases'):
                if not row['draft'] and not row['prerelease'] and row['published_at']:
                    published[row['tag_name']] = date.fromisoformat(row['published_at'][:10]).isoformat()
            commits.update(extra)
            releases = published
        except (SubprocessError, OSError, KeyError, ValueError, TypeError) as error:
            print('::warning::Using checked-in journal snapshot (' + type(error).__name__ + ')')
    return commits, releases


def render(root, refresh):
    commits, releases = records(refresh)
    path = root / 'updates'
    for sha in data['highlights']:
        if sha not in commits or not all(row[4].get(sha) for row in languages.values()):
            raise ValueError('Incomplete milestone translations or missing evidence')
    path.mkdir(exist_ok=True)
    (path / 'filter.js').write_text("""const input = document.querySelector('input');
const rows = [...document.querySelectorAll('li')];
input.addEventListener('input', () => {
  const query = input.value.trim().toLowerCase();
  let count = 0;
  for (const row of rows) {
    row.hidden = !(row.textContent + ' ' + row.id).toLowerCase().includes(query);
    if (!row.hidden) count++;
  }
  document.querySelector('output').value = query ? String(count) : '';
});
""")
    (path / 'journal.css').write_text("""
:root{color-scheme:light dark;--accent:light-dark(#00604e,#77e4cc)}
body{font:1rem/1.6 system-ui;margin:0}html[data-theme=dark]{color-scheme:dark}html[data-theme=light]{color-scheme:light}.reading{margin:0 auto;padding:5rem 5vw 6rem;max-width:58rem}
a{color:var(--accent);text-underline-offset:.2em;overflow-wrap:anywhere}
h1{font-size:clamp(2rem,6vw,3.6rem);line-height:1.14;letter-spacing:-.025em}
nav{display:flex;flex-wrap:wrap;gap:.35rem 1rem;font: .92rem monospace}
input{font:inherit;width:90%;padding:.7rem;border:1px solid;border-radius:.5rem}
ul{list-style:none;padding:0}li{padding:.55rem 0;border-top:1px solid #8885}
time,code{font: .92rem monospace;direction:ltr;display:inline-block;margin-inline-end:1rem}
:target{background:#40b39d30}h2{margin-top:2rem}summary{cursor:pointer}
""")
    alternatives = ''.join(f'<link rel="alternate" hreflang="{lang}" href="{base}/updates/{lang}/">' for lang in languages)
    alternatives += f'<link rel="alternate" hreflang="x-default" href="{base}/updates/en/">'
    menu = ''.join(f'<a hreflang="{lang}" href="/updates/{lang}/">{lang}</a>' for lang in languages)
    artifacts = ''.join(f'<li><time>{day}</time><a dir="ltr" href="{github}/releases/tag/{quote(tag,safe="")}">{escape(tag)}</a></li>'
                        for tag, day in sorted(releases.items(), key=lambda item: item[1], reverse=True))
    archive = ''.join(f'<li id="{sha}"><time>{day}</time><a href="{github}/commit/{sha}"><code>{sha[:12]}</code></a></li>\n'
                      for sha, day in sorted(commits.items(), key=lambda item: item[1], reverse=True))
    sitemap = root / 'sitemap.xml'
    xml = sitemap.read_text()
    english = root / 'en/index.html'
    root_english = not english.exists() or 're8ch-navigator' not in english.read_text()
    for lang, (title, published, changes, search, labels) in languages.items():
        locale = path / lang
        locale.mkdir(exist_ok=True)
        home = '/' if lang == 'en' and root_english else f'/{lang}/'
        url = f'{base}/updates/{lang}/'
        direction = 'rtl' if lang in ('ar','he','fa','ur') else 'ltr'
        highlights = ''
        for sha in reversed(data["highlights"]):
            label = labels[sha]
            highlights += f'<li id="note-{sha}"><time>{commits[sha]}</time><a href="{github}/commit/{sha}">{escape(label)}</a> <code>{sha[:10]}</code></li>'
        summary = escape(data['summary'].get(lang, ''))
        description = escape(' · '.join(labels.values()))
        index = root / home.strip('/') / 'index.html'
        html = index.read_text()
        card = '<script defer src="https://brand-assets.re8ch.com/dist/contact/v1/card.js"></script>'
        if card not in html:
            html = html.replace('</head>', card + '</head>', 1)
        inquiry = '产品咨询' if lang.startswith('zh') else 'Contact sales'
        def sales_link(source):
            return f'<a style="color:inherit;text-decoration:underline" href="https://re8ch.com/inquire?site={data["host"]}&amp;page={source}">{inquiry}</a>'
        if 're8ch.com/inquire?' not in html:
            html = with_inquiry(html, sales_link(home))

        nav, footer = components(html, lang, home)
        html = with_footer(html, lang, footer)
        page = f"""<!doctype html>
<html lang="{lang}" dir="{direction}"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{brand} · {title}</title><meta name="description" content="{description}">
<link rel="canonical" href="{url}">{alternatives}
<link rel="stylesheet" href="/updates/journal.css"><script defer src="/updates/filter.js"></script>{CHROME}<script defer src="https://brand-assets.re8ch.com/dist/contact/v1/card.js"></script></head>
<body>{nav}<div class="reading"><header><a href="{home}">{brand}</a> · <a dir="ltr" href="{github}">{repo} ↗</a>
<h1>{title}</h1><p>{sales_link(f"/updates/{lang}/")}</p><nav dir="ltr">{menu}</nav></header>
<main><p>{summary}</p><ul>{highlights}</ul><input type="search" aria-label="{search}" placeholder="{search}"> <output aria-live="polite"></output>
<h2><a href="{github}/releases">{published}</a> · {len(releases)}</h2><ul>{artifacts}</ul>
<h2><a href="{github}/commits/main/">{changes}</a> · {len(commits)}</h2>
<ul>{archive}</ul></main></div>{footer}</body></html>"""
        (locale/'index.html').write_text(page)
        if lang == 'en':
            recovery(root, nav, footer, home)
            (path/'index.html').write_text(page.replace(sales_link('/updates/en/'), sales_link('/updates/')))
        link = f'<p style="text-align:center;padding:1rem"><a style="color:inherit;text-decoration:underline" href="/updates/{lang}/">{title} · GitHub ↗</a></p>'
        if f'href="/updates/{lang}/"' not in html:
            if '</main>' not in html:
                raise ValueError(str(index))
            html = html.replace('</main>',link+'</main>',1)
        index.write_text(html)
        if f'<loc>{url}</loc>' not in xml:
            xml = xml.replace('</urlset>', f'<url><loc>{url}</loc></url>\n</urlset>')
    ElementTree.fromstring(xml)
    if xml.count('<loc>'+base+'/updates/') != len(languages):
        raise ValueError('Journal sitemap is incomplete')
    sitemap.write_text(xml)
    print(brand, len(languages), 'locales,', len(commits), 'commits,', len(releases), 'artifacts')


if __name__ == '__main__':
    render(Path(sys.argv[1]), '--refresh' in sys.argv)
