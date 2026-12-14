"""Render customer deployment badges and README tables from customers.json.

A badge states one scoped receipt: its workflow run date and the last
published runtime snapshot. It never aggregates services or implies live
health; unpublished runtime evidence stays "unpublished".
"""
from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REGISTRY = ROOT / 'customers/customers.json'
SITE = 'https://biziops.github.io/identity-gitops/customer-status/'
RUNS = 'https://github.com/biziops/identity-gitops/actions/runs/'
START, END = '<!-- customer-deployments:start -->', '<!-- customer-deployments:end -->'
HEADERS = {'en': ('Customer', 'Product', 'Deployment receipt'), 'zh': ('客户', '产品', '交付记录')}
PRODUCTS = {'identity': 'Identity', 'billing': 'Billing', 'bifurcate': 'Bifurcate'}
READMES = {'en': ROOT / 'README.md', 'zh': ROOT / 'README.zh-CN.md'}
PAGES = {'en': (ROOT / 'site/index.html', ''), 'zh': (ROOT / 'site/zh-CN/index.html', '../')}
SITE_START, SITE_END = '<!-- customer-deployments:start -->', '<!-- customer-deployments:end -->'
COLORS = {'blue': '#0969da', 'lightgrey': '#57606a'}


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


def badge(receipt: dict) -> dict:
    state = health(receipt)
    return {'schemaVersion': 1, 'label': receipt['service'],
            'message': f"{receipt['date']} · {state}",
            'color': 'blue' if state == 'healthy' else 'lightgrey', 'cacheSeconds': 1800}


def svg(value: dict) -> str:
    label, message = html.escape(value['label']), html.escape(value['message'])
    left, right = 12 + round(6.5 * len(value['label'])), 12 + round(6.5 * len(value['message']))
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{left + right}" height="20" role="img" '
            f'aria-label="{label}: {message}"><title>{label}: {message}</title>'
            f'<rect width="{left + right}" height="20" rx="3" fill="{COLORS[value["color"]]}"/>'
            f'<path d="M3 0h{left - 3}v20H3a3 3 0 0 1-3-3V3a3 3 0 0 1 3-3z" fill="#30363d"/>'
            f'<g fill="white" text-anchor="middle" font-family="Verdana,sans-serif" font-size="11">'
            f'<text x="{left / 2}" y="14">{label}</text>'
            f'<text x="{left + right / 2}" y="14">{message}</text></g></svg>\n')


def name(customer: dict, receipt: dict) -> str:
    return f"{customer['id']}-{receipt['service']}-deployment"


def render(out: Path, registry: dict | None = None) -> list[Path]:
    registry = registry or json.loads(REGISTRY.read_text())
    out.mkdir(parents=True, exist_ok=True)
    written, index = [], []
    for customer, product, receipt in receipts(registry):
        value = badge(receipt)
        index.append({'customer': customer['id'], 'product': product, 'service': receipt['service'],
                      'date': receipt['date'], 'health': health(receipt), 'run': receipt['run'],
                      'badge': name(customer, receipt) + '.svg', 'endpoint': name(customer, receipt) + '.json'})
        base = out / name(customer, receipt)
        base.with_suffix('.json').write_text(json.dumps(value, indent=2) + '\n')
        base.with_suffix('.svg').write_text(svg(value))
        written += [base.with_suffix('.json'), base.with_suffix('.svg')]
    (out / 'index.json').write_text(json.dumps({'schemaVersion': 1, 'receipts': index}, indent=2) + '\n')
    return written + [out / 'index.json']


def table(registry: dict, lang: str) -> str:
    """One row per product so each badge keeps its natural width on GitHub."""
    rows = [START, '| ' + ' | '.join(HEADERS[lang]) + ' |', '| --- | --- | --- |']
    cells: dict[tuple[str, str], list[str]] = {}
    labels = {}
    for customer, product, receipt in receipts(registry):
        labels[customer['id']] = customer.get('name', customer['id'].upper())
        cells.setdefault((customer['id'], product), []).append(
            f"[![{receipt['service']}]({SITE}{name(customer, receipt)}.svg)]({receipt['run']})")
    for (customer_id, product), badges in cells.items():
        rows.append(f"| {labels[customer_id]} | {PRODUCTS.get(product, product)} | {' '.join(badges)} |")
    return '\n'.join(rows + [END])


def site_table(registry: dict, lang: str, prefix: str) -> str:
    customer_head, product_head, receipt_head = HEADERS[lang]
    rows = [SITE_START, f'<table><thead><tr><th>{customer_head}</th><th>{product_head}</th><th>{receipt_head}</th></tr></thead><tbody>']
    cells: dict[tuple[str, str], list[str]] = {}
    labels = {}
    for customer, product, receipt in receipts(registry):
        label = html.escape(customer.get('name', customer['id'].upper()))
        if customer.get('homepage', '').startswith('https://'):
            label = f'<a href="{html.escape(customer["homepage"])}">{label}</a>'
        labels[customer['id']] = label
        value = badge(receipt)
        alt = html.escape(f"{value['label']}: {value['message']}")
        cells.setdefault((customer['id'], product), []).append(
            f'<a href="{receipt["run"]}"><img alt="{alt}" height="20" '
            f'src="{prefix}customer-status/{name(customer, receipt)}.svg"></a>')
    for (customer_id, product), images in cells.items():
        rows.append(f'<tr><th scope="row">{labels[customer_id]}</th>'
                    f'<td>{html.escape(PRODUCTS.get(product, product))}</td><td><div class="badges">{"".join(images)}</div></td></tr>')
    return '\n'.join(rows + ['</tbody></table>', SITE_END])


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
        for lang, path in READMES.items():
            current = path.read_text()
            wanted = replace(current, table(registry, lang))
            if wanted != current:
                stale.append(path.name)
                if args.readme == 'write':
                    path.write_text(wanted)
        for lang, (path, prefix) in PAGES.items():
            current = path.read_text()
            wanted = replace(current, site_table(registry, lang, prefix))
            if wanted != current:
                stale.append(str(path.relative_to(ROOT)))
                if args.readme == 'write':
                    path.write_text(wanted)
        if stale and args.readme == 'check':
            raise SystemExit('customer deployment table is stale in ' + ', '.join(stale)
                             + '; run python operations/customers/deployment_badges.py --readme write')


if __name__ == '__main__':
    main()
