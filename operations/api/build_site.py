"""Stage only reviewed static content; no runtime API generation."""
from pathlib import Path
import argparse
import html
import shutil
import hashlib
import json
import re
import sys
ROOT = Path(__file__).resolve().parents[2]

SITE = 'https://bzops.net'
PAGES = ('home', 'apps', 'usage', 'connect', 'apis', 'deploy')
# The pages that show something of the person who signed in.
SIGN_IN_PAGES = ('home', 'account', 'apps', 'usage')
# What a provider may offer on its own pages. Each name is also the label in the text files.
MANAGE = ('security', 'organizations', 'billing')
ANALYTICS = '<script defer referrerpolicy="no-referrer" src="https://re8ch.com/cdn/analytics/v1.js"></script>'


def home(lang):
    return '/' if lang == 'en' else f'/{lang}/'


def sign_in():
    """Which identity providers each page accepts: one source, or a federation of several."""
    config = json.loads((ROOT / 'site/src/sign-in.json').read_text())
    for name, provider in config['providers'].items():
        # A domain is signed in to through bzops.net; an issuer is used directly by the browser.
        if ('domain' in provider) == ('issuer' in provider):
            raise ValueError('a provider needs either a domain or an issuer: ' + name)
        if not provider.get('issuer', 'https://').startswith('https://'):
            raise ValueError('the issuer must use HTTPS: ' + name)
        if 'logo' in provider and not (ROOT / 'site/shell' / provider['logo']).is_file():
            raise ValueError('missing logo: ' + name)
        for label, address in provider.get('manage', {}).items():
            if label not in MANAGE or not address.startswith('https://'):
                raise ValueError('unknown or insecure account page: ' + name)
    pages = {}
    for page, rule in config['pages'].items():
        if page != 'default' and page not in SIGN_IN_PAGES:
            raise ValueError('nobody signs in on this page: ' + page)
        if set(rule) not in ({'source'}, {'federation'}):
            raise ValueError('a page needs either a source or a federation: ' + page)
        accepted = rule.get('federation') or [rule.get('source')]
        known = set(config['providers']) | ({'*'} if 'federation' in rule else set())
        if not set(accepted) <= known or len(set(accepted)) != len(accepted):
            raise ValueError('unknown or repeated provider: ' + page)
        pages[page] = accepted
    return {'providers': config['providers'],
            'pages': {page: pages.get(page, pages['default']) for page in SIGN_IN_PAGES}}


def pages():
    """One template and one text file per language make the home page of every language."""
    source = ROOT / 'site/src'
    sys.path.insert(0, str(ROOT / 'operations/customers'))
    from deployment_badges import REGISTRY, site_table
    registry = json.loads(REGISTRY.read_text())
    template = (source / 'page.html').read_text()
    languages = json.loads((source / 'order.json').read_text())
    texts = {lang: json.loads((source / f'locales/{lang}.json').read_text()) for lang in languages}
    # The CDN keeps files for hours, so a changed file gets a new address.
    assets = b''.join((ROOT / 'site' / name).read_bytes() for name in ('boot.js', 'hub.css', 'hub.js', 'lens.js'))
    version = hashlib.sha256(assets).hexdigest()[:10]
    shell = json.loads((ROOT / 'site/shell/source.json').read_text())['release']
    sources = script(sign_in())
    options = json.dumps([{'value': lang, 'label': texts[lang]['label'], 'href': home(lang)} for lang in languages],
                         ensure_ascii=False)
    alternates = '\n'.join(f'<link rel="alternate" hreflang="{lang}" href="{SITE}{home(code)}">'
                           for lang, code in [(lang, lang) for lang in languages] + [('x-default', 'en')])
    for lang, text in texts.items():
        if text.keys() != texts['en'].keys():
            raise ValueError('incomplete texts: ' + lang)
        about = {'@context': 'https://schema.org', '@type': 'SoftwareSourceCode', 'name': 'biziops Identity GitOps',
                 'description': text['d_home'], 'codeRepository': 'https://github.com/biziops/identity-gitops',
                 'url': SITE + home(lang), 'inLanguage': lang,
                 'publisher': {'@type': 'Organization', 'name': 'biziops', 'url': 'https://github.com/biziops'},
                 'subjectOf': {'@type': 'APIReference', 'name': 'biziops native APIs', 'url': SITE + '/api/'}}
        links = [{'label': text[page], 'href': '#' + page} for page in PAGES]
        plain = {**text, 'lang': lang, 'path': home(lang), 'v': version, 'shell': shell, 'languages': options,
                 'links': json.dumps(links, ensure_ascii=False),
                 'protocol_file': '.zh' if lang.startswith('zh') else ''}
        ready = {'alternates': alternates, 'customers': site_table(registry, (text['customer'], text['native'], text['usage'])),
                 'analytics': ANALYTICS if lang in ('en', 'zh-CN') else '',
                 'jsonld': script(about), 'texts': script(text), 'sources': sources}
        yield home(lang), re.sub(r'{{(\w+)}}', lambda m: ready[m[1]] if m[1] in ready
                                 else html.escape(plain[m[1]], quote=True), template)


def script(value):
    return json.dumps(value, ensure_ascii=False).replace('<', '\\u003c')


def build(output):
    output = Path(output)
    if output.exists():
        raise ValueError('output must be absent')
    shutil.copytree(ROOT / 'site', output, ignore=lambda folder, _: ['src'] if Path(folder) == ROOT / 'site' else [])
    for path, page in pages():
        folder = output / path.strip('/')
        folder.mkdir(exist_ok=True)
        (folder / 'index.html').write_text(page)
    shutil.copytree(ROOT / 'api', output / 'api')
    sys.path.insert(0, str(ROOT / 'operations/customers'))
    from deployment_badges import render
    render(output / 'customer-status')
    inventory = json.loads((ROOT / 'api/contracts.json').read_text())
    for contract in inventory['contracts']:
        raw = (ROOT / contract['source']).read_bytes()
        if hashlib.sha256(raw).hexdigest() != contract['sha256']:
            raise ValueError('stale API source digest: ' + contract['id'])
        projection = ROOT / 'api/contracts' / (contract['id'] + '.json')
        if hashlib.sha256(projection.read_bytes()).hexdigest() != contract['projectionSha256']:
            raise ValueError('stale API projection: ' + contract['id'])

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', required=True)
    build(parser.parse_args().output)
