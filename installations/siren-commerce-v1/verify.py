"""Offline comparison only. No API, database, credential or release access."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

HERE = Path(__file__).resolve().parent
# Exact reviewed bytes of #602. Changes require review of both SQL and Pod.
PINS = {
    'preflight.yaml': 'd9cf13d0e1771dad407723ed2af61e7ba2a88fd97e5be37a17d7cb17d5774a2d',
    'access-proposal.yaml': '6692affe6a9fd15303514237f0aa21ae61d3cec7b87f4f61221ba03c52ff35b1',
}


def check_files(root=HERE):
    for name, digest in PINS.items():
        if hashlib.sha256((root / name).read_bytes()).hexdigest() != digest:
            raise ValueError('reviewed installation proposal changed')


def unique(pairs):
    if len(pairs) != len(dict(pairs)):
        raise ValueError('duplicate evidence field')
    return dict(pairs)


def compare(text, rw, ro):
    if len(text) > 65536 or rw == ro or not all(re.fullmatch(r'[a-z][a-z0-9_]{0,62}', x) for x in (rw, ro)):
        raise ValueError('distinct login names required')
    # psql -At prints four objects. json_agg can span multiple lines.
    decoder = json.JSONDecoder(object_pairs_hook=unique)
    parts = []
    for _ in range(4):
        text = text.lstrip()
        obj, end = decoder.raw_decode(text)
        text = text[end:]
        if type(obj) is not dict:
            raise ValueError('unexpected preflight row')
        parts.append(obj)
    target, users, migrations, offer = parts
    if text.strip() or set(target) != {'database', 'create_role', 'schema_create',
                                       'read_billing_accounts', 'read_payment_registry'}:
        raise ValueError('unexpected preflight output')
    if (target['database'] != 're8ch_billing' or target['create_role'] is not True
            or target['read_billing_accounts'] is not True or type(target['read_payment_registry']) is not bool
            or set(target['schema_create']) != {'billing', 'payment', 'payment_api', 'bifurcate_metering'}
            or not all(v is True for v in target['schema_create'].values())):
        raise ValueError('shared database prerequisites not established')
    if set(users) != {'payment_role_candidates'} or type(users['payment_role_candidates']) is not list:
        raise ValueError('missing role inventory')
    roles = {}
    for row in users['payment_role_candidates']:
        if (set(row) != {'rolname', 'payment_api', 'reader', 'writer', 'event_writer', 'connected'}
                or row['rolname'] in roles or type(row['connected']) is not bool
                or row['event_writer'] is not None):
            raise ValueError('ambiguous role inventory or existing event writer')
        roles[row['rolname']] = row
    for login, write in ((rw, True), (ro, False)):
        row = roles.get(login)
        if not row or row['reader'] is not True or row['writer'] is not write or row['payment_api'] is not write:
            raise ValueError('observed privileges contradict endpoint mapping')
    if (set(migrations) != {'migration_markers'} or set(offer) != {'paypal_130'}
            or set(migrations['migration_markers']) != {str(i) for i in range(122, 132) if i != 130}
            or offer['paypal_130'] is not False
            or not all(v is False for v in migrations['migration_markers'].values())):
        raise ValueError('incomplete evidence or existing migrations require inspection')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rw', required=True)
    parser.add_argument('--ro', required=True)
    args = parser.parse_args()
    try:
        check_files()
        compare(sys.stdin.read(65537), args.rw, args.ro)
    except (ValueError, TypeError, KeyError, OSError):
        sys.exit('Preflight mismatch. Inspect authorized installation evidence.')
    print('Shared database first-install markers match. No authorization or deployment.')
