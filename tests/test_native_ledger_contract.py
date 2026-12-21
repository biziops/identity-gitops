"""openapi/native-ledger.json is complete for the native ledger SQL surface (#517)."""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'operations/api'))
import native_ledger_contract as contract  # noqa: E402


def test_contract_is_generated_and_complete():
    subprocess.run([sys.executable, str(ROOT / 'operations/api/native_ledger_contract.py'), '--check'], check=True)


def test_every_native_ledger_function_is_an_operation():
    spec = json.loads((ROOT / 'openapi/native-ledger.json').read_text())
    ops = {v['post']['operationId'] for v in spec['paths'].values()}
    assert ops == set(contract.functions())
    assert {'book_accounts', 'book_register', 'book_transaction', 'book_report', 'book_quotas', 'my_wallets'} <= ops


def test_request_bodies_are_closed():
    spec = json.loads((ROOT / 'openapi/native-ledger.json').read_text())
    for path, item in spec['paths'].items():
        body = item['post']['requestBody']['content']['application/json']['schema']
        if item['post']['requestBody']['required']:
            assert body['additionalProperties'] is False, path
