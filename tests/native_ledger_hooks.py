"""Schemathesis hooks for the native ledger live contract (postgres/tests/native_ledger_live.sh).

Random UUIDs almost never name a fixture row, so most generated calls would stop at 404.
For schema-valid bodies, swap identifier parameters for ids that exist in the disposable
fixture (NATIVE_LEDGER_IDS) about half the time, so positive paths reach the ledger logic.
Negative cases are left untouched: they must still be rejected.
"""
import json
import os
import random

import schemathesis

IDS = json.loads(os.environ.get('NATIVE_LEDGER_IDS', '{}'))
KEYS = {'p_quota': 'quota', 'p_model': 'model', 'p_measurement': 'measurement',
        'p_wallet': 'wallet', 'wallet_id': 'wallet', 'p_owner_account': 'wallet'}


@schemathesis.hook
def map_body(ctx, body):
    if not isinstance(body, dict):
        return body
    for param, kind in KEYS.items():
        if param in body and IDS.get(kind) and random.random() < 0.5:
            body[param] = IDS[kind]
    return body
