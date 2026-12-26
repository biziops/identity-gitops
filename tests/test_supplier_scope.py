from pathlib import Path
import sys
import pytest
import yaml
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'operations/releases'))
from profile import validate_contract
ROOT = Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('name', ['egress-fabric', 'opensandbox-system', 're8ch-ledger', 're8ch-neo4j'])
def test_mixed_legacy_domains_cannot_be_published_by_identity(name):
    with pytest.raises(ValueError, match='frozen'):
        validate_contract(ROOT / 'contracts' / ('identity-access-domain-' + name + '.yaml'))


def test_only_exact_billing_pair_can_be_published(monkeypatch):
    path = ROOT / 'contracts/identity-access-domain-supabase-pg-re8ch.yaml'
    assert validate_contract(path)['namespace'] == 'supabase-pg-re8ch'
    contract = yaml.safe_load(path.read_text())
    contract['spec']['authorization']['objectNames'].append('unrelated')
    monkeypatch.setattr(Path, 'read_text', lambda self: yaml.safe_dump(contract))
    with pytest.raises(ValueError, match='frozen'):
        validate_contract(path)
