#!/usr/bin/env python3
"""Generate and check openapi/native-ledger.json (biziops/identity-gitops#517).

Complete: the operations are exactly the Identity ``api.*`` functions whose latest SQL
definition calls ``native_ledger.call`` (the native ledger surface of PostgREST). A
function without an operation, or an operation without a function, fails ``--check``.
Closed: every request body is derived from the SQL signature with
``additionalProperties: false``; every response body comes from
contracts/native-ledger.responses.json, and errors use the PostgREST error object.

  native_ledger_contract.py           rewrite openapi/native-ledger.json
  native_ledger_contract.py --check   fail on any drift
"""
import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'openapi/native-ledger.json'
RESPONSES = ROOT / 'contracts/native-ledger.responses.json'
SERVER = 'https://db-rw.re8ch.com/identity/rest/v1/rpc'
# Operations whose billing side the disposable split fixture (postgres/tests/check.sh) does not
# install; Schemathesis cannot exercise them there, so they carry no live evidence yet.
NOT_IN_FIXTURE = {'billing_wallets', 'credit_wallet_read', 'credit_reconcile', 'credit_wallet_ensure',
                  'funds_pool_create', 'funds_pool_read', 'funds_pool_deposit', 'funds_pool_withdraw',
                  'credit_exchange_quote', 'credit_exchange_execute', 'bifurcate_resource_usage'}
READ = re.compile(r'^(my_|book_|billing_wallets$|credit_wallet_read$|credit_reconcile$|funds_pool_read$|'
                  r'bifurcate_(model|quota)_read$|bifurcate_quota_reconcile$|bifurcate_resource_)')

TYPES = {
    'uuid': {'type': 'string', 'format': 'uuid'},
    'text': {'type': 'string'},
    'timestamptz': {'type': 'string', 'format': 'date-time'},
    'numeric': {'type': 'number'},
    'bigint': {'type': 'integer', 'format': 'int64'},
    'integer': {'type': 'integer', 'format': 'int32'},
    'boolean': {'type': 'boolean'},
    'jsonb': {'type': 'object'},
}
NO_NUL = '^[^\\u0000]*$'
ERROR = {'type': 'object', 'required': ['code', 'message'],
         'properties': {'code': {'type': 'string'}, 'message': {'type': 'string'},
                        'details': {'type': 'string', 'nullable': True}, 'hint': {'type': 'string', 'nullable': True}}}
ERRORS = {'400': 'Invalid input (SQLSTATE 22023, 22P02, 22007, 22008, P0001)',
          '401': 'Missing or invalid bearer session',
          '403': 'Session, membership, scope or ownership denied (SQLSTATE 42501)',
          '404': 'Unknown resource or not exposed',
          '409': 'Idempotency conflict (SQLSTATE 23505)'}


def functions():
    defs = {}
    for f in sorted((ROOT / 'sql').glob('*.sql')):
        s = f.read_text()
        for m in re.finditer(r'create (?:or replace )?function api\.(\w+)\(([^)]*)\)\s*returns\s+(\w+)(.*?)\$\$(.*?)\$\$', s, re.S | re.I):
            defs[m.group(1)] = dict(source=f.name, args=m.group(2), body=m.group(5))
        for m in re.finditer(r'drop function (?:if exists )?api\.(\w+)', s, re.I):
            defs.pop(m.group(1), None)
    return {k: v for k, v in defs.items() if 'native_ledger.call' in v['body']}


def params(args):
    out = []
    for part in [p.strip() for p in re.split(r',(?![^(]*\))', ' '.join(args.split())) if p.strip()]:
        m = re.fullmatch(r'(\w+)\s+(\w+)(\s+default\s+.+)?', part, re.I)
        if not m:
            raise SystemExit('cannot parse parameter: ' + part)
        name, typ, default = m.group(1), m.group(2).lower(), m.group(3)
        if typ not in TYPES:
            raise SystemExit(f'unmapped SQL type {typ}')
        schema = dict(TYPES[typ])
        if default and re.search(r'default\s+null', default, re.I):
            schema['nullable'] = True
        out.append((name, schema, default is None))
    return out


def build():
    fns = functions()
    spec = json.loads(RESPONSES.read_text())
    responses, refinements = spec['responses'], spec.get('requests', {})
    unknown = {f'{o}.{p}' for o, ps in refinements.items() for p in ps
               if o not in fns or p not in {n for n, _, _ in params(fns[o]['args'])}}
    if unknown:
        raise SystemExit(f'request refinements for unknown parameters: {sorted(unknown)}')
    missing, extra = sorted(set(fns) - set(responses)), sorted(set(responses) - set(fns))
    if missing or extra:
        raise SystemExit(f'response schemas missing for {missing}; responses without a function: {extra}')
    paths = {}
    for name in sorted(fns):
        ps = params(fns[name]['args'])
        props = {}
        for n, sch, _ in ps:
            sch = {**sch, **refinements.get(name, {}).get(n, {})}
            if sch.get('type') == 'string' and 'enum' not in sch and 'pattern' not in sch and 'format' not in sch:
                sch['pattern'] = NO_NUL  # PostgreSQL text cannot hold U+0000 (SQLSTATE 22P05)
            props[n] = sch
        # Without parameters PostgREST ignores the body entirely, so the contract cannot close it.
        body = ({'type': 'object', 'additionalProperties': False, 'properties': props} if ps else
                {'description': 'Ignored: the function takes no parameters'})
        req = [n for n, _, r in ps if r]
        if req:
            body['required'] = req
        errs = dict(ERRORS)
        if name == 'book_report':
            errs['501'] = 'Report kind not implemented yet (SQLSTATE 0A000)'
        paths['/' + name] = {'post': {
            'operationId': name,
            'summary': ('Read ' if READ.match(name) else 'Write ') + name.replace('_', ' '),
            'description': f'Identity api.{name} (sql/{fns[name]["source"]}), dispatched to the billing ledger by native_ledger.call.',
            'tags': ['read' if READ.match(name) else 'write'],
            'x-native-ledger': {'source': 'sql/' + fns[name]['source'], 'liveFixture': name not in NOT_IN_FIXTURE},
            # PostgREST calls a function without parameters for an empty or absent body.
            'requestBody': {'required': bool(ps), 'content': {'application/json': {'schema': body}}},
            'responses': {'200': {'description': 'Result', 'content': {'application/json': {'schema': responses[name]}}},
                          **{c: {'description': d, 'content': {'application/json': {'schema': {'$ref': '#/components/schemas/Error'}}}}
                             for c, d in errs.items()}},
        }}
    return {
        'openapi': '3.0.3',
        'info': {'title': 'Native ledger', 'version': '1.0.0',
                 'description': 'Identity PostgREST RPCs over the native GnuCash ledger: wallets, journals, funds pools, '
                                'exchange, Bifurcate models/quotas/measurements and the scoped book reads. '
                                'GoTrue session and active organization are resolved in Identity. '
                                'Generated by operations/api/native_ledger_contract.py; do not edit by hand.'},
        'servers': [{'url': SERVER}],
        'security': [{'session': []}],
        'components': {'securitySchemes': {'session': {'type': 'http', 'scheme': 'bearer', 'bearerFormat': 'JWT'}},
                       'schemas': {'Error': ERROR}},
        'paths': paths,
    }


def main(argv):
    text = json.dumps(build(), ensure_ascii=False, indent=1) + '\n'
    if argv[:1] == ['--check']:
        if not OUT.exists() or OUT.read_text() != text:
            raise SystemExit('openapi/native-ledger.json is stale; run operations/api/native_ledger_contract.py')
        print(f'native ledger contract complete: {text.count(chr(34) + "operationId" + chr(34))} operations')
        return 0
    OUT.write_text(text)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
