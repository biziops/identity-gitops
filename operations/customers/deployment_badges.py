"""Render customer status badges (pillars-infra network-gitops style).

Per customer: a native badge for the last successful apply and a usage badge.
A customer that opted in publishes a signed report from its livehook
(customers/USAGE.md); Pages fetches it, verifies the signature against the
declared public key and re-validates the allowlist. Without reporting, native
state comes from the verified dated receipts and usage stays "reporting off".
Missing or invalid evidence never becomes success; old success turns stale.
"""
from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REGISTRY = ROOT / 'customers/customers.json'
SITE = 'https://bzops.net/'
STATUS = SITE + 'customer-status/'
RUNS = 'https://github.com/biziops/identity-gitops/actions/runs/'
START, END = '<!-- customer-deployments:start -->', '<!-- customer-deployments:end -->'
HEADERS = {'en': ('Customer', 'Last successful native apply', 'Usage'),
           'zh': ('客户', '最近一次成功的原生交付', '用量')}
READMES = {'en': ROOT / 'README.md', 'zh': ROOT / 'README.zh-CN.md'}
sys.path.insert(0, str(ROOT / 'customers/livehook'))
import report as status_report  # noqa: E402

USAGE_DOC = 'https://github.com/biziops/identity-gitops/blob/main/customers/USAGE.md'


def receipts(registry: dict):
    for customer in registry['customers']:
        for product, deployment in customer['deployments'].items():
            for receipt in deployment['receipts']:
                if not receipt['run'].startswith(RUNS) or not re.fullmatch(r'[0-9]+', receipt['run'][len(RUNS):]):
                    raise ValueError(f"{receipt['service']}: receipt must link one run of this repository")
                if not re.fullmatch(r'[0-9a-f]{40}', receipt['sourceRevision']):
                    raise ValueError(f"{receipt['service']}: sourceRevision must be a full commit SHA")
                dt.date.fromisoformat(receipt['date'])
                yield customer, product, receipt


def health(receipt: dict) -> str:
    observation = receipt.get('runtimeObservation') or {}
    status = observation.get('status', '')
    if status.startswith('healthy') and observation.get('date'):
        return 'healthy'
    if status.startswith('degraded') and observation.get('date'):
        return 'degraded'
    return 'unpublished'


def endpoint(label: str, message: str, color: str) -> dict:
    return {'schemaVersion': 1, 'label': label, 'message': message, 'color': color, 'cacheSeconds': 1800}


def native(customer: dict, today: dt.date, report: dict | None = None) -> dict:
    window = dt.timedelta(hours=customer['reporting']['nativeStaleAfterHours'])
    if report:
        outcome, applied = report['native']['outcome'], report['native']['appliedHour']
        if outcome != 'applied':
            return endpoint(customer['name'], outcome, 'red' if outcome == 'blocked' else 'yellow')
        if not applied:
            return endpoint(customer['name'], 'not reporting', 'lightgrey')
        if today - dt.date.fromisoformat(applied[:10]) > window:
            return endpoint(customer['name'], 'stale', 'lightgrey')
        return endpoint(customer['name'], 'native reconcile applied', 'brightgreen')
    dates = [dt.date.fromisoformat(r['date']) for d in customer['deployments'].values() for r in d['receipts']]
    if not dates:
        return endpoint(customer['name'], 'not reporting', 'lightgrey')
    if today - max(dates) > window:
        return endpoint(customer['name'], 'stale', 'lightgrey')
    return endpoint(customer['name'], 'native reconcile applied', 'brightgreen')


def usage(customer: dict, report: dict | None = None) -> dict:
    label = customer['name'] + ' usage'
    if not customer['reporting'].get('statusUrl'):
        return endpoint(label, 'reporting off', 'lightgrey')
    if not report:
        return endpoint(label, 'not reporting', 'lightgrey')
    return endpoint(label, status_report.usage_message(report), 'blue')


def fetch_report(customer: dict, now: dt.datetime) -> dict | None:
    """Fetch and verify an opted-in customer's signed livehook report."""
    reporting = customer['reporting']
    url = reporting.get('statusUrl', '')
    if not url.startswith('https://') or not reporting.get('publicKey'):
        return None
    try:
        request = urllib.request.Request(url, headers={'User-Agent': 'biziops-status-pages'})
        with urllib.request.urlopen(request, timeout=10) as response:
            envelope = json.loads(response.read(65536))
        return status_report.verify(envelope, customer['id'], reporting['publicKey'], now,
                                    reporting.get('usageStaleAfterHours', 24))
    except Exception as error:  # a broken report degrades to "not reporting", never fails Pages
        print(f"::warning::{customer['id']} status report rejected: {type(error).__name__}")
        return None


def shields(customer: dict, kind: str) -> str:
    target = urllib.parse.quote(f"{STATUS}{customer['id']}-{kind}.json", safe='')
    return f'https://img.shields.io/endpoint?url={target}'


def render(out: Path, registry: dict | None = None, today: dt.date | None = None, reports: dict | None = None) -> list[Path]:
    registry = registry or json.loads(REGISTRY.read_text())
    now = dt.datetime.now(dt.timezone.utc)
    today = today or now.date()
    if reports is None:
        reports = {c['id']: fetch_report(c, now) for c in registry['customers']}
    out.mkdir(parents=True, exist_ok=True)
    written, index = [], {'schemaVersion': 1, 'customers': [], 'receipts': []}
    for customer in registry['customers']:
        report = reports.get(customer['id'])
        badges = {'native': native(customer, today, report), 'usage': usage(customer, report)}
        for kind, value in badges.items():
            path = out / f"{customer['id']}-{kind}.json"
            path.write_text(json.dumps(value, indent=2) + '\n')
            written.append(path)
        index['customers'].append({'id': customer['id'], 'name': customer['name'],
                                   'native': badges['native']['message'], 'usage': badges['usage']['message']})
    for customer, product, receipt in receipts(registry):
        index['receipts'].append({'customer': customer['id'], 'product': product, 'service': receipt['service'],
                                  'date': receipt['date'], 'health': health(receipt), 'run': receipt['run']})
    (out / 'index.json').write_text(json.dumps(index, indent=2) + '\n')
    return written + [out / 'index.json']


def table(registry: dict, lang: str) -> str:
    rows = [START, '| ' + ' | '.join(HEADERS[lang]) + ' |', '| --- | --- | --- |']
    for c in registry['customers']:
        name = c['name'].replace('|', '\\|')
        rows.append(f"| {name} | [![{name} native receipt]({shields(c, 'native')})]({SITE}#customers) "
                    f"| [![{name} usage]({shields(c, 'usage')})](customers/USAGE.md) |")
    return '\n'.join(rows + [END])


def site_table(registry: dict, headers: tuple) -> str:
    """The table of the site, rendered by operations/api/build_site.py in every language."""
    heads = [html.escape(h, quote=True) for h in headers]
    rows = ['<table><thead><tr>' + ''.join(f'<th>{h}</th>' for h in heads) + '</tr></thead><tbody>']
    for c in registry['customers']:
        name = html.escape(c['name'])
        label = f'<a href="{html.escape(c["homepage"])}">{name}</a>' if c.get('homepage', '').startswith('https://') else name
        cells = [f'<a href="{SITE}customer-status/index.json"><img alt="{name} native receipt" height="20" src="{html.escape(shields(c, "native"))}"></a>',
                 f'<a href="{USAGE_DOC}"><img alt="{name} usage" height="20" src="{html.escape(shields(c, "usage"))}"></a>']
        rows.append(f'<tr><th scope="row">{label}</th>' + ''.join(
            f'<td data-label="{head}">{cell}</td>' for head, cell in zip(heads[1:], cells)) + '</tr>')
    return '\n'.join(rows + ['</tbody></table>'])


def replace(text: str, block: str) -> str:
    start, end = text.index(START), text.index(END) + len(END)
    return text[:start] + block + text[end:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--readme', choices=['write', 'check'])
    parser.add_argument('--out', type=Path)
    args = parser.parse_args()
    registry = json.loads(REGISTRY.read_text())
    if args.out:
        render(args.out, registry)
    if args.readme:
        stale = []
        targets = [(p, table(registry, l)) for l, p in READMES.items()]
        for path, block in targets:
            current = path.read_text()
            wanted = replace(current, block)
            if wanted != current:
                stale.append(str(path.relative_to(ROOT)))
                if args.readme == 'write':
                    path.write_text(wanted)
        if stale and args.readme == 'check':
            raise SystemExit('customer deployment table is stale in ' + ', '.join(stale)
                             + '; run python operations/customers/deployment_badges.py --readme write')


if __name__ == '__main__':
    main()
