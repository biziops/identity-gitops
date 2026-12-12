import sys
import json
from pathlib import Path

import pytest
import yaml

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'operations/releases'))
import repository_provenance as p
from profile import replay_provenance, REPLAY_WORKFLOW

ROOT = Path(__file__).resolve().parents[1]


def test_every_historical_contract_is_immutable_and_uses_new_execution():
    records = json.loads((ROOT / 'operations/releases/historical-provenance.json').read_text())
    assert len(records['contracts']) == 15
    for release_id, entry in records['contracts'].items():
        current = ROOT / 'contracts' / f'{release_id}.yaml'
        if not current.exists():
            import hashlib
            assert hashlib.sha256((ROOT / entry['path']).read_bytes()).hexdigest() == entry['sha256']
            continue
        if p.digest(p.canonical(yaml.safe_load(current.read_text()))) != entry['successorContractDigest']:
            with pytest.raises(ValueError, match='publish a reviewed release'):
                p.replay_contract(current, p.reference(p.LEGACY, release_id))
            assert p.replay_contract(current, p.reference(p.CURRENT, release_id)) == current
            continue
        selected = p.replay_contract(current, p.reference(p.LEGACY, release_id))
        assert selected == ROOT / entry['path']
        historical = yaml.safe_load(selected.read_text())
        assert historical['spec']['provenance']['repository'] == p.LEGACY
        assert replay_provenance(historical)['repository'] == p.CURRENT
        assert replay_provenance(historical)['workflow'] == REPLAY_WORKFLOW
        assert p.replay_contract(current, p.reference(p.CURRENT, release_id)) == current


@pytest.mark.parametrize('fault', ['target', 'authorization', 'inventory', 'reference', 'commitment'])
def test_legacy_replay_rejects_unreviewed_changes(tmp_path, monkeypatch, fault):
    original = ROOT / 'contracts/identity-access-domain-supabase-identity.yaml'
    value = yaml.safe_load(original.read_text())
    release_id = value['metadata']['name']
    reference = p.reference(p.LEGACY, release_id)
    if fault == 'target':
        value['spec']['target']['cluster'] = 'another-cluster'
    elif fault == 'authorization':
        value['spec']['authorization']['forceConflictObjects'] = ['core/Secret/demo/demo']
    elif fault == 'inventory':
        value['metadata']['labels'] = {'unreviewed': 'change'}
    elif fault == 'reference':
        reference = 'oci://ghcr.io/untrusted/identity-gitops-release/' + release_id
    else:
        records = json.loads((ROOT / 'operations/releases/historical-provenance.json').read_text())
        entry = records['contracts'][release_id]
        legacy = tmp_path / entry['path']
        legacy.parent.mkdir(parents=True)
        legacy.write_bytes((ROOT / entry['path']).read_bytes() + b'\n')
        index = tmp_path / 'operations/releases/historical-provenance.json'
        index.parent.mkdir(parents=True, exist_ok=True)
        index.write_text(json.dumps(records))
        monkeypatch.setattr(p, 'ROOT', tmp_path)
    path = tmp_path / 'current.yaml'
    path.write_text(yaml.safe_dump(value))
    with pytest.raises(ValueError):
        p.replay_contract(path, reference)
