from pathlib import Path
import sys
import pytest
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'operations/releases'))
from profile import validate_contract
ROOT = Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('name', ['egress-fabric', 'opensandbox-system', 're8ch-ledger', 're8ch-neo4j', 'supabase-pg-re8ch'])
def test_mixed_legacy_domains_cannot_be_published_by_identity(name):
    with pytest.raises(ValueError, match='frozen'):
        validate_contract(ROOT / 'contracts' / ('identity-access-domain-' + name + '.yaml'))
