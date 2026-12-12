import copy
import pytest
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "operations/releases"))
import retire_legacy_runtime as migration


def test_detach_is_version_guarded_and_preserves_other_mounts():
    obj = {'metadata': {'uid': 'synthetic', 'resourceVersion': '7'}, 'spec': {'template': {'spec': {
        'containers': [{'name': 'router', 'volumeMounts': [{'name': 'config'}, {'name': 'superposition-seed'}]}],
        'volumes': [{'name': 'config'}, {'name': 'superposition-seed'}]}}}}
    original = copy.deepcopy(obj)
    patch = migration.detach_patch(obj)
    assert patch[:2] == [{'op': 'test', 'path': '/metadata/uid', 'value': 'synthetic'},
                         {'op': 'test', 'path': '/metadata/resourceVersion', 'value': '7'}]
    assert [x['path'] for x in patch[2:]] == ['/spec/template/spec/containers/0/volumeMounts/1', '/spec/template/spec/volumes/1']
    assert obj == original


def test_retirement_has_no_persistent_or_credential_targets():
    assert {kind for rows in migration.RETIREMENTS.values() for _, kind, _ in rows} == {'deployments.apps', 'statefulsets.apps', 'services', 'configmaps', 'jobs.batch'}


def test_inactive_duplicate_retirement_refuses_a_new_active_writer(monkeypatch):
    monkeypatch.setattr(migration, 'read', lambda *args: {'status': {'readyReplicas': 1}})
    monkeypatch.setattr(migration.subprocess, 'run', lambda *args, **kwargs: pytest.fail('must not delete active metering'))
    with pytest.raises(ValueError, match='became active'):
        migration.retire(migration.METERING)


def test_other_services_do_not_consult_peer_retirement(monkeypatch):
    monkeypatch.setattr(migration, 'read', lambda *args: pytest.fail('must not read peer service'))
    migration.retire('identity-access-domain-auth')


def test_historical_job_cleanup_refuses_active_job(monkeypatch):
    monkeypatch.setattr(migration, 'read', lambda *args: {'status': {'active': 1}})
    monkeypatch.setattr(migration.subprocess, 'run', lambda *args, **kwargs: pytest.fail('must not delete active job'))
    with pytest.raises(ValueError, match='became active'):
        migration.retire('identity-access-domain-supabase-billing')
