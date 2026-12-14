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
COLUMNS = {
    'en': ('Customer', [('identity', 'Identity'), ('billing', 'Billing'), ('bifurcate', 'Bifurcate')]),
    'zh': ('客户', [('identity', 'Identity'), ('billing', 'Billing'), ('bifurcate', 'Bifurcate')]),
}
READMES = {'en': ROOT / 'README.md', 'zh': ROOT / 'README.zh-CN.md'}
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
            'message': f"deployed {receipt['date']} · health {state}",
            'color': 'blue' if state == 'healthy' else 'lightgrey', 'cacheSeconds': 1800}


def svg(value: dict) -> str:
    label, message = html.escape(value['label']), html.escape(value['message'])
    left, right = 16 + 7 * len(value['label']), 16 + 7 * len(value['message'])
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{left + right}" height="24" role="img" '
            f'aria-label="{label}: {message}"><title>{label}: {message}</title>'
            f'<rect width="{left + right}" height="24" rx="4" fill="{COLORS[value["color"]]}"/>'
            f'<path d="M0 0h{left}v24H0z" fill="#30363d"/>'
            f'<g fill="white" text-anchor="middle" font-family="Verdana,sans-serif" font-size="11">'
            f'<text x="{left / 2}" y="16">{label}</text>'
            f'<text x="{left + right / 2}" y="16">{message}</text></g></svg>\n')


def name(customer: dict, receipt: dict) -> str:
    return f"{customer['id']}-{receipt['service']}-deployment"


def render(out: Path, registry: dict | None = None) -> list[Path]:
    registry = registry or json.loads(REGISTRY.read_text())
    out.mkdir(parents=True, exist_ok=True)
    written = []
    for customer, _, receipt in receipts(registry):
        value = badge(receipt)
        base = out / name(customer, receipt)
        base.with_suffix('.json').write_text(json.dumps(value, indent=2) + '\n')
        base.with_suffix('.svg').write_text(svg(value))
        written += [base.with_suffix('.json'), base.with_suffix('.svg')]
    return written


def table(registry: dict, lang: str) -> str:
    first, columns = COLUMNS[lang]
    rows = [START, '| ' + ' | '.join([first] + [title for _, title in columns]) + ' |',
            '| ' + ' | '.join(['---'] * (len(columns) + 1)) + ' |']
    by_customer: dict[str, dict[str, list[str]]] = {}
    labels = {}
    for customer, product, receipt in receipts(registry):
        labels[customer['id']] = customer.get('name', customer['id'].upper())
        cell = f"[![{receipt['service']}]({SITE}{name(customer, receipt)}.svg)]({receipt['run']})"
        by_customer.setdefault(customer['id'], {}).setdefault(product, []).append(cell)
    for customer_id, products in by_customer.items():
        cells = [labels[customer_id]] + ['<br>'.join(products.get(product, ['—'])) for product, _ in columns]
        rows.append('| ' + ' | '.join(cells) + ' |')
    return '\n'.join(rows + [END])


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
        if stale and args.readme == 'check':
            raise SystemExit('customer deployment table is stale in ' + ', '.join(stale)
                             + '; run python operations/customers/deployment_badges.py --readme write')


if __name__ == '__main__':
    main()
