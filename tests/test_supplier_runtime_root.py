import json
from pathlib import Path
import subprocess
import yaml

ROOT = Path(__file__).resolve().parents[1]


def test_active_root_contains_only_owned_products():
    items = [d for d in yaml.safe_load_all(subprocess.check_output(
        ['kubectl', 'kustomize', str(ROOT / 'clusters/re8ch')], text=True)) if d]
    assert {d['metadata'].get('namespace') for d in items} == {
        'auth', 'supabase-identity', 'supabase-billing', 'payments', 'observability-ai'}
    assert not any(d['metadata']['name'] in {'re8ch-catalog', 're8ch-catalog-public'} for d in items)
    assert not any('toolhive' in d['metadata']['name'] for d in items)
    assert not any(d['metadata']['name'].startswith(('hyperswitch', 'superposition')) for d in items)
    assert not any(d['metadata']['name'].startswith(('supabase-agent-', 'supabase-oauth-clients-')) for d in items)


def test_customer_extensions_have_no_supplier_writer():
    contracts = [yaml.safe_load(p.read_text()) for p in (ROOT / 'contracts').glob('identity-access-domain-*.yaml')]
    assert len(contracts) == 5
    assert all(c['spec']['target']['namespace'] in {
        'auth', 'supabase-identity', 'supabase-billing', 'payments', 'observability-ai'} for c in contracts)
    payments = next(c for c in contracts if c['spec']['target']['namespace'] == 'payments')
    assert 're8ch-catalog' not in payments['spec']['authorization']['objectNames']
    assert payments['spec']['lifecycle']['prune'] is False


def test_supplier_reconciler_contains_no_agent_runtime_special_cases():
    text = (ROOT / "operations/releases/receipt_reconcile.py").read_text()
    assert "toolhive" not in text.lower()
    assert "agent-runtime-domain" not in text
