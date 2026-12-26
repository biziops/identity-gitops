"""Contract drift and incomplete execution claims must fail closed."""
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('api_conformance', ROOT / 'operations/api/conformance.py')
conformance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(conformance)


def fixture_root(tmp_path):
    for name in ('api', 'contracts', 'openapi', 'functions'):
        shutil.copytree(ROOT / name, tmp_path / name)
    return tmp_path


def test_declared_boundary_is_closed_without_claiming_runtime_completeness():
    result = conformance.verify()
    assert result['contracts'] == 12
    assert result['operations'] > 70
    assert result['runtimeCompleteness'] == 'not asserted'


def test_source_drift_fails(tmp_path):
    root = fixture_root(tmp_path)
    with (root / 'openapi/identity-session.json').open('a') as file:
        file.write('\n')
    with pytest.raises(ValueError, match='stale source lock'):
        conformance.verify(root)


def test_missing_operation_obligation_fails(tmp_path):
    root = fixture_root(tmp_path)
    path = root / 'contracts/api-capabilities.json'
    doc = json.loads(path.read_text())
    doc['obligations'].pop()
    path.write_text(json.dumps(doc))
    with pytest.raises(ValueError, match='capability obligations'):
        conformance.verify(root)


def receipts():
    contracts = json.loads((ROOT / 'api/contracts.json').read_text())['contracts']
    contract = next(c for c in contracts if c['id'] == 'identity-session')
    obligations = json.loads((ROOT / 'contracts/api-capabilities.json').read_text())['obligations']
    return [dict(key=o['key'], dimension=dimension, result='pass', schemaSha256=contract['sha256'],
                 implementationRevision='a' * 40, environment='disposable', evidenceRef='fixture://test-only')
            for o in obligations if o['key'].startswith('identity-session:') for dimension in o['requires']]


@pytest.mark.parametrize('mutation', ['missing', 'skip', 'duplicate', 'digest', 'revision', 'foreign', 'evidence'])
def test_invalid_execution_receipts_fail(mutation):
    data = receipts()
    if mutation == 'missing':
        data.pop()
    elif mutation == 'skip':
        data[0]['result'] = 'skip'
    elif mutation == 'duplicate':
        data.append(copy.deepcopy(data[0]))
    elif mutation == 'digest':
        data[0]['schemaSha256'] = '0' * 64
    elif mutation == 'revision':
        data[0]['implementationRevision'] = 'main'
    elif mutation == 'foreign':
        data[0]['key'] = 'commerce:listCommerceOrders'
    elif mutation == 'evidence':
        del data[0]['evidenceRef']
    with pytest.raises(ValueError):
        conformance.verify(receipts=data, service='identity-session')


def test_scoped_receipts_are_not_peer_service_evidence():
    assert conformance.verify(receipts=receipts(), service='identity-session')['runtimeCompleteness'] == 'scoped receipts complete'
    with pytest.raises(ValueError):
        conformance.verify(receipts=receipts(), service='commerce')


@pytest.mark.parametrize('name', ['payment-credits', 'commerce'])
def test_payment_target_schema_matches_owned_contract(name):
    targets = yaml.safe_load((ROOT / '.re8ch/api-conformance.yaml').read_text())['targets']
    target, = (t for t in targets if t['name'] == name)
    contracts = json.loads((ROOT / 'api/contracts.json').read_text())['contracts']
    contract, = (c for c in contracts if c['id'] == name)
    assert target['schemaPath'] == contract['source']
    assert target['schemaSha256'] == hashlib.sha256((ROOT / contract['source']).read_bytes()).hexdigest()
