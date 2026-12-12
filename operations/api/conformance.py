"""Check contract closure and optional revision-bound execution receipts."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import yaml

ROOT = Path(__file__).resolve().parents[2]
METHODS = {'get', 'post', 'put', 'patch', 'delete', 'head', 'options'}


def operations(doc):
    return [{'method': method.upper(), 'path': path, 'operationId': operation['operationId']}
            for path, item in doc['paths'].items() for method, operation in item.items()
            if method in METHODS]


def references(value):
    if isinstance(value, dict):
        if '$ref' in value:
            yield value['$ref']
        for item in value.values():
            yield from references(item)
    elif isinstance(value, list):
        for item in value:
            yield from references(item)


def verify(root=ROOT, receipts=None, service=None):
    inventory = json.loads((root / 'api/contracts.json').read_text())
    standard = json.loads((root / 'contracts/api-capabilities.json').read_text())
    expected = {}
    for contract in inventory['contracts']:
        raw = (root / contract['source']).read_bytes()
        if hashlib.sha256(raw).hexdigest() != contract['sha256']:
            raise ValueError('stale source lock: ' + contract['id'])
        doc = yaml.safe_load(raw)
        projection = json.loads((root / 'api/contracts' / (contract['id'] + '.json')).read_text())
        routed = {**doc, 'servers': [{'url': contract['server']}]}
        if projection != routed:
            raise ValueError('deployment projection differs from producer contract')
        actual = operations(doc)
        if actual != contract['operations']:
            raise ValueError('operation inventory drift: ' + contract['id'])
        if len({op['operationId'] for op in actual}) != len(actual):
            raise ValueError('duplicate operationId within contract')
        for ref in references(doc):
            if not ref.startswith('#/'):
                raise ValueError('unlocked external schema reference')
            target = doc
            for segment in ref[2:].split('/'):
                target = target[segment.replace('~1', '/').replace('~0', '~')]
        for op in actual:
            body = doc['paths'][op['path']][op['method'].lower()]
            if not body.get('responses') or 'security' not in body and 'security' not in doc:
                raise ValueError('missing response/security contract')
            expected[contract['id'] + ':' + op['operationId']] = contract
    obligations = {o['key']: o for o in standard['obligations']}
    if len(obligations) != len(standard['obligations']) or obligations.keys() != expected.keys():
        raise ValueError('missing, duplicate or unknown capability obligations')
    if receipts is not None:
        selected = {key: contract for key, contract in expected.items()
                    if service is None or contract['id'] == service}
        if not selected:
            raise ValueError('unknown service')
        seen = set()
        for receipt in receipts:
            key = receipt['key']
            if key not in selected:
                raise ValueError('receipt outside selected contract')
            dimension = receipt['dimension']
            pair = (key, dimension)
            if dimension not in obligations[key]['requires'] or pair in seen:
                raise ValueError('unexpected or duplicate receipt')
            if (receipt['result'] != 'pass' or receipt['schemaSha256'] != selected[key]['sha256']
                    or not re.fullmatch(r'[0-9a-f]{40}', receipt['implementationRevision'])
                    or not receipt.get('evidenceRef') or receipt.get('environment') not in
                    {'disposable', 'customer-native'}):
                raise ValueError('failed, stale or unbound receipt')
            seen.add(pair)
        required = {(key, dim) for key in selected for dim in obligations[key]['requires']}
        if seen != required:
            raise ValueError('incomplete execution evidence: ' + str(len(required - seen)))
    return {'contracts': len(inventory['contracts']), 'operations': len(expected),
            'contractClosure': True, 'runtimeCompleteness': 'not asserted' if receipts is None else 'scoped receipts complete'}


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--receipts', type=Path)
    parser.add_argument('--service')
    args = parser.parse_args()
    print(json.dumps(verify(receipts=json.loads(args.receipts.read_text()) if args.receipts else None,
                            service=args.service)))
