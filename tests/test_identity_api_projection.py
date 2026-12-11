from pathlib import Path
import hashlib
import importlib.util
import json
import pytest
import yaml
ROOT = Path(__file__).resolve().parents[1]

def load_script(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'operations/api' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

def test_byte_locked_separate_contracts():
    lock = json.loads((ROOT / 'api/identity/source-lock.json').read_text())
    assert lock['repository'] == 'biziops/identity-gitops'
    assert lock['sourceDirectory'] == 'openapi'
    assert set(lock['files']) == {f'identity-{name}.yaml' for name in ('users','organization','privacy')}
    for name, digest in lock['files'].items():
        data = (ROOT / 'api/identity' / name).read_bytes()
        assert hashlib.sha256(data).hexdigest() == digest
        schema = yaml.safe_load(data)
        assert schema['openapi'] == '3.0.3'
        assert schema['paths']
    manifest = json.loads((ROOT / 'api/identity/docs/vendor-manifest.json').read_text())
    assert manifest['version'] == '1.87.0'
    for name, digest in manifest['files'].items():
        assert hashlib.sha256((ROOT / 'api/identity/docs' / name).read_bytes()).hexdigest() == digest

def test_site_and_ownership(tmp_path):
    build = load_script('build_site')
    output = tmp_path / 'pages'
    build.build(output)
    assert (output / 'api/identity/index.html').is_file()
    assert (output / 'api/ownership.json').read_bytes() == (ROOT / 'api/ownership.json').read_bytes()
    assert 'api/identity/' in (output / 'index.html').read_text()
    with pytest.raises(ValueError):
        build.build(output)

@pytest.mark.parametrize('actions', [[], ['skip'], ['fail'], ['pass','pass']])
def test_required_contract_rejects_missing_skipped_or_failed(actions):
    module = load_script('assert_contract_execution')
    with pytest.raises(ValueError):
        module.verify(json.dumps({'Test':'TestPlatformUsersSchemathesis','Action':action}) for action in actions)

def test_required_contract_accepts_actual_pass():
    load_script('assert_contract_execution').verify([json.dumps({'Test':'TestPlatformUsersSchemathesis','Action':'pass'})])

def test_coverage_projects_actual_operations_without_facade_conflation():
    coverage = json.loads((ROOT / 'api/identity/coverage.json').read_text())
    for contract in coverage['contracts']:
        schema = yaml.safe_load((ROOT / 'api/identity' / contract['file']).read_text())
        expected = {(path, method.upper(), operation.get('operationId')) for path, methods in schema['paths'].items() for method, operation in methods.items() if method in ('get','post','put','patch','delete','head','options')}
        assert {(op['path'], op['method'], op['operationId']) for op in contract['operations']} == expected
        assert contract['coverageGap']
    organization = next(item for item in coverage['contracts'] if item['file'] == 'identity-organization.yaml')
    assert all(op['path'].startswith('/rpc/') for op in organization['operations'])
    assert 'different /v2/organizations' in organization['coverageGap']


def test_contract_jobs_use_supplier_source_without_external_credentials():
    workflow = yaml.safe_load((ROOT / '.github/workflows/validate.yml').read_text())
    for name in ('identity-api-contract', 'identity-api-disposable-integration'):
        for step in workflow['jobs'][name]['steps']:
            assert 'repository' not in step.get('with', {})
            assert 'ssh-key' not in step.get('with', {})
    assert workflow['permissions'] == {'contents': 'read'}
    load_script('verify_owned_product').verify()
