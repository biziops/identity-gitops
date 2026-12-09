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
    assert lock['sourceSHA'] == '4a03121c52ffbec1abf2f7160cb106a2b5d56630'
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


def producer_fixture(tmp_path):
    """Small Git fixture tests the verifier boundary, not producer API behavior."""
    import subprocess
    source = tmp_path / 'producer'
    projection = tmp_path / 'consumer/api/identity'
    (source / 'openapi').mkdir(parents=True)
    projection.mkdir(parents=True)
    for name in ('users', 'organization', 'privacy'):
        filename = f'identity-{name}.yaml'
        data = (ROOT / 'api/identity' / filename).read_bytes()
        (source / 'openapi' / filename).write_bytes(data)
        (projection / filename).write_bytes(data)
    def git(*args):
        return subprocess.check_output(['git', '-C', str(source), *args], text=True).strip()
    git('init', '-q')
    git('add', '.')
    git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', '-c', 'commit.gpgsign=false', 'commit', '-qm', 'fixture')
    lock = json.loads((ROOT / 'api/identity/source-lock.json').read_text())
    lock['sourceSHA'] = git('rev-parse', 'HEAD')
    (projection / 'source-lock.json').write_text(json.dumps(lock))
    return source, projection, git


def test_producer_verifier_accepts_clean_exact_fixture(tmp_path):
    source, projection, _ = producer_fixture(tmp_path)
    load_script('verify_producer_projection').verify(source, projection.parents[1])


def test_producer_verifier_rejects_projection_and_local_hash_changed_together(tmp_path):
    source, projection, _ = producer_fixture(tmp_path)
    path = projection / 'identity-users.yaml'
    path.write_bytes(path.read_bytes() + b'\n# consumer-invented change\n')
    lock_path = projection / 'source-lock.json'
    lock = json.loads(lock_path.read_text())
    lock['files'][path.name] = hashlib.sha256(path.read_bytes()).hexdigest()
    lock_path.write_text(json.dumps(lock))
    with pytest.raises(ValueError, match='differs from pinned producer'):
        load_script('verify_producer_projection').verify(source, projection.parents[1])


@pytest.mark.parametrize('change', ['dirty', 'untracked', 'head', 'extra', 'missing'])
def test_producer_verifier_rejects_untrusted_boundary(tmp_path, change):
    source, projection, _ = producer_fixture(tmp_path)
    if change == 'dirty':
        (source / 'openapi/identity-users.yaml').write_text('changed')
    elif change == 'untracked':
        (source / 'untracked').write_text('changed')
    elif change == 'head':
        path = projection / 'source-lock.json'
        lock = json.loads(path.read_text())
        lock['sourceSHA'] = '0' * 40
        path.write_text(json.dumps(lock))
    elif change == 'extra':
        (projection / 'invented.yaml').write_text('invented')
    else:
        (projection / 'identity-users.yaml').unlink()
    with pytest.raises(ValueError):
        load_script('verify_producer_projection').verify(source, projection.parents[1])


def test_producer_checkouts_use_only_scoped_read_key_without_persistence():
    workflow = yaml.safe_load((ROOT / '.github/workflows/validate.yml').read_text())
    count = 0
    for job_name in ('identity-api-contract', 'identity-api-disposable-integration'):
        job = workflow['jobs'][job_name]
        checkouts = [step for step in job['steps'] if step.get('with', {}).get('repository') == 're8ch/cloud-functions']
        assert len(checkouts) == 1
        args = checkouts[0]['with']
        assert args['ssh-key'] == '${{ secrets.IDENTITY_PRODUCER_READ_KEY }}'
        assert args['persist-credentials'] is False
        assert args['ref'] == '4a03121c52ffbec1abf2f7160cb106a2b5d56630'
        assert 'token' not in args
        count += 1
    assert count == 2
    assert workflow['permissions'] == {'contents': 'read'}
