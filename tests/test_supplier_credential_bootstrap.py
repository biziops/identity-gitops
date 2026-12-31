import importlib.util
import json
from pathlib import Path
import pytest

ROOT = Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'operations/bootstrap' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_realtime_existing_data_stops_before_any_credential_operation(monkeypatch, tmp_path):
    module = load('provision_billing_realtime_key')
    calls = []
    def read(argv, **kwargs):
        calls.append(argv)
        return '1\n'
    monkeypatch.setattr(module.subprocess, 'check_output', read)
    with pytest.raises(RuntimeError, match='tenant data exists'):
        module.provision('synthetic-recipient', tmp_path / 'backup')
    assert len(calls) == 1 and 'psql' in calls[0]
    assert not (tmp_path / 'backup').exists()


def test_existing_pull_binding_is_not_read_or_rotated(monkeypatch, capsys):
    module = load('project_registry_pull_binding')
    calls = []
    def read(argv, **kwargs):
        calls.append(argv)
        return 'secret/biziops-ghcr-pull\n'
    monkeypatch.setattr(module.subprocess, 'check_output', read)
    module.project()
    assert len(calls) == 1 and calls[0][-1] == 'name'
    assert 'no credential rotation' in capsys.readouterr().out


def test_pull_projection_rejects_unexpected_source_type(monkeypatch):
    module = load('project_registry_pull_binding')
    replies = iter(['', json.dumps({'type': 'Opaque'})])
    monkeypatch.setattr(module.subprocess, 'check_output', lambda *args, **kwargs: next(replies))
    monkeypatch.setattr(module.subprocess, 'run', lambda *args, **kwargs: pytest.fail('must not create a binding'))
    with pytest.raises(ValueError, match='unexpected binding type'):
        module.project()


def test_pull_binding_reaches_only_reviewed_namespaces(monkeypatch):
    module = load('project_registry_pull_binding')
    monkeypatch.setattr(module.subprocess, 'check_output', lambda *args, **kwargs: pytest.fail('must not read'))
    with pytest.raises(ValueError, match='reviewed'):
        module.project('default')
    source = {'type': 'kubernetes.io/dockerconfigjson', 'data': {'.dockerconfigjson': 'eyJhdXRocyI6eyJnaGNyLmlvIjp7ImF1dGgiOiJ4In19fQ=='}}
    replies = iter(['', json.dumps(source)])
    created = []
    monkeypatch.setattr(module.subprocess, 'check_output', lambda *args, **kwargs: next(replies))
    monkeypatch.setattr(module.subprocess, 'run', lambda *args, **kwargs: created.append(json.loads(kwargs['input'])))
    module.project('re8ch-bzops')
    assert [item['metadata']['namespace'] for item in created] == ['re8ch-bzops']
