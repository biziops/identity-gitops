import importlib
from pathlib import Path

import pytest


@pytest.fixture
def delivery(monkeypatch):
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[1] / 'operations/assurance'))
    return importlib.import_module('deliver')


@pytest.mark.parametrize('service,publish', [('identity', True), ('billing', False)])
def test_delivery_needs_exact_run_and_observation(delivery, monkeypatch, service, publish):
    commands = []
    def dispatch(*args):
        commands.append(args)
        return 'https://github.com/biziops/identity-gitops/actions/runs/123'
    monkeypatch.setattr(delivery, 'output', dispatch)
    monkeypatch.setattr(delivery.subprocess, 'run', lambda *a, **kw: None)
    status = {'head_sha': 'rev', 'conclusion': 'success'}
    jobs = {'jobs': []}
    monkeypatch.setattr(delivery, 'api', lambda path: jobs if path.endswith('/jobs') else status)
    with pytest.raises(SystemExit, match='observation'):
        delivery.dispatch(service, 'rev', publish)
    jobs['jobs'].append({'conclusion': 'success', 'steps': [
        {'name': 'Observe runtime health (read-only)', 'conclusion': 'success'}]})
    with pytest.raises(SystemExit, match='revision'):
        delivery.dispatch(service, 'other', publish)
    assert delivery.dispatch(service, 'rev', publish) == '123'
    assert all(('execute=true' in cmd) == publish and any(
        'supabase-' + service in arg for arg in cmd) for cmd in commands)
