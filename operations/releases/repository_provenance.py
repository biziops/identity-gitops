"""Bind migrated execution to exact, unmodified historical build contracts."""
import copy
import hashlib
import json
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
CURRENT = 'biziops/identity-gitops'
LEGACY = 're8ch/identity-gitops'


def reference(repository, release_id):
    if repository not in {CURRENT, LEGACY}:
        raise ValueError('untrusted Identity artifact repository')
    owner = repository.split('/')[0]
    return f'oci://ghcr.io/{owner}/identity-gitops-release/{release_id}'


def replay_contract(path, bundle_reference):
    current = yaml.safe_load(path.read_text())
    release_id = current['metadata']['name']
    if bundle_reference == reference(CURRENT, release_id):
        if current['spec']['provenance']['repository'] != CURRENT:
            raise ValueError('current artifact requires the current supplier contract')
        return path
    if bundle_reference != reference(LEGACY, release_id):
        raise ValueError('accepted bundle is outside the Identity release repository')
    record = json.loads((ROOT / 'operations/releases/historical-provenance.json').read_text())
    entry = record['contracts'].get(release_id)
    if not entry:
        raise ValueError('no reviewed historical contract for this release')
    historical_path = ROOT / entry['path']
    raw = historical_path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != entry['sha256']:
        raise ValueError('historical contract commitment differs')
    historical = yaml.safe_load(raw)
    if historical['spec']['provenance']['repository'] != LEGACY:
        raise ValueError('historical build repository differs')
    normalized = copy.deepcopy(historical)
    normalized['spec']['source']['repository'] = CURRENT
    normalized['spec']['provenance']['repository'] = CURRENT
    normalized['spec']['provenance']['signer'] = f'https://github.com/{CURRENT}/.github/workflows/static-release.yml@refs/heads/main'
    if normalized != current:
        raise ValueError('contract changed beyond reviewed repository handoff; publish a reviewed release')
    return historical_path
