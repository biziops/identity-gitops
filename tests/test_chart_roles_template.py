"""Migration 118 must carry exactly the vendored cloud-service-distribution chart."""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def test_sql_chart_block_matches_vendored_template():
    subprocess.run([sys.executable, str(ROOT / 'operations/books/chart_sql.py'), '--check'], check=True)


def test_every_production_owner_kind_has_a_role():
    chart = json.loads((ROOT / 'contracts/cloud-service-distribution.chart.json').read_text())
    roles = {a['role'] for a in chart['accounts'] if a.get('role')}
    sql = (ROOT / 'sql/118_billing_chart_roles.sql').read_text()
    for role in ('consumer-wallet', 'issuance', 'platform-fee', 'quota-escrow', 'exchange-pool'):
        assert role in roles, role
        assert f"then '{role}'" in sql, role
