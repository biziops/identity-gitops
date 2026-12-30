import json
from pathlib import Path
import subprocess
import yaml

ROOT = Path(__file__).resolve().parents[1]


MIGRATION_NS = 'supabase-pg-re8ch'
MIGRATION_NAMES = ['billing-catalog-approval-v1', 'billing-catalog-collaboration-v1', 'billing-catalog-direct-v1', 'billing-catalog-eighti-meta-v1', 'billing-catalog-installed-v1', 'billing-catalog-invocation-v1', 'billing-catalog-native-mcp-v1', 'billing-catalog-openapi-grant-v1', 'billing-catalog-provider-v1', 'billing-catalog-publication-v1', 'billing-eighti-confirm-v1', 'billing-eighti-health-v1', 'billing-eighti-hive-v1', 'billing-eighti-inbox-v1', 'billing-eighti-install-v2', 'billing-eighti-mailcheck-v1', 'billing-eighti-maildiag-v1', 'billing-eighti-mesh-v1', 'billing-eighti-meta-v1', 'billing-eighti-peer-v1', 'billing-eighti-read-v1', 'billing-eighti-renew-v1', 'billing-eighti-resolver-v1', 'billing-eighti-resolver-v2', 'billing-eighti-services-v1', 'billing-eighti-subscription-v1']


def test_active_root_contains_only_owned_products():
    items = [d for d in yaml.safe_load_all(subprocess.check_output(
        ['kubectl', 'kustomize', str(ROOT / 'clusters/re8ch')], text=True)) if d]
    migration = [d for d in items if d['metadata'].get('namespace') == MIGRATION_NS]
    assert sorted((d['apiVersion'], d['kind'], d['metadata']['name']) for d in migration) == sorted(
        (api, kind, name) for name in MIGRATION_NAMES
        for api, kind in [('batch/v1', 'CronJob' if name == 'billing-eighti-mesh-v1' else 'Job'), ('v1', 'ConfigMap')])
    assert {d['metadata'].get('namespace') for d in items if d not in migration} == {
        'auth', 'supabase-identity', 'supabase-billing', 'payments', 'observability-ai'}
    assert not any(d['metadata']['name'] in {'re8ch-catalog', 're8ch-catalog-public'} for d in items)
    assert not any('toolhive' in d['metadata']['name'] for d in items)
    assert not any(d['metadata']['name'].startswith(('hyperswitch', 'superposition')) for d in items)
    assert not any(d['metadata']['name'].startswith(('supabase-agent-', 'supabase-oauth-clients-')) for d in items)


def test_only_reviewed_billing_migration_can_target_customer_database():
    contracts = [yaml.safe_load(p.read_text()) for p in (ROOT / 'contracts').glob('identity-access-domain-*.yaml')]
    migration, = [c for c in contracts if c['spec']['target']['namespace'] == MIGRATION_NS]
    auth = migration['spec']['authorization']
    assert auth['objectNames'] == MIGRATION_NAMES
    assert sorted(auth['resources']) == ['batch/CronJob', 'batch/Job', 'core/ConfigMap']
    assert auth['allowClusterScoped'] is False
    assert migration['spec']['lifecycle']['prune'] is False
    contracts.remove(migration)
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


def test_catalog_migration_uses_exact_supplier_sql_and_existing_billing_pod():
    for module in ('catalog-provider', 'catalog-approval', 'catalog-collaboration', 'catalog-eighti-meta', 'catalog-installed', 'catalog-invocation', 'catalog-native-mcp', 'catalog-publication'):
        cm, job = yaml.safe_load_all((ROOT / f'clusters/re8ch/{module}.yaml').read_text())
        _, reviewed = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
        assert cm['immutable'] is True
        assert cm['data'] == {'migration.sql': (ROOT / f'operations/migrations/{module}-v1/migration.sql').read_text()}
        reviewed['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
        assert job['spec'] == reviewed['spec']


def test_installation_only_projects_reviewed_nonsecret_inputs():
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-install.yaml').read_text())
    _, template = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    name = 'billing-eighti-install-v2'
    pod = template['spec']['template']['spec']
    pod['volumes'][0]['configMap']['name'] = name
    for key in ('organization', 'installation', 'accountUID', 'issuer'):
        pod['containers'][0]['env'].append({
            'name': 'INSTALL_' + key.upper(), 'valueFrom': {'configMapKeyRef': {
                'name': 'billing-eighti-install-input-v1', 'key': key}}})
    assert template['spec'] == job['spec']
    assert cm['immutable'] is True
    base = ROOT / 'operations/migrations/eighti-install-v2'
    tools = json.loads((base / 'tools.json').read_text())
    assert [t['name'] for t in tools] == ['definition.update', 'agent.register', 'access.grant', 'access.revoke']
    assert all(t['upstreamName'] == t['name'] for t in tools)
    data = json.dumps(tools, separators=(',', ':'), ensure_ascii=False)
    assert cm['data'] == {'migration.sql': (base / 'migration.sql').read_text().replace('@TOOLS@', data)}


def test_local_display_names_use_a_portable_null_guard():
    import re
    tools = json.loads((ROOT / 'operations/migrations/eighti-install-v2/tools.json').read_text())
    by_name = {t['name']: t['inputSchema'].get('properties') for t in tools}
    for properties in (by_name['definition.update'], by_name['agent.register']['definition']['properties']):
        pattern = properties['displayName']['pattern']
        assert pattern == r'^[^\x00]*$'  # Supported by the Go and ECMAScript regex engines.
        assert re.fullmatch(pattern, 'Agent') and not re.fullmatch(pattern, 'A\x00B')


def test_eighti_service_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-services-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-services.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_resolver_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-resolver-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-resolver.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_read_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-read-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-read.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_confirm_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-confirm-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-confirm.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_resolver_retry_changes_only_job_and_configmap_names():
    old = (ROOT / 'clusters/re8ch/eighti-resolver.yaml').read_text()
    retry = (ROOT / 'clusters/re8ch/eighti-resolver-v2.yaml').read_text()
    assert retry == old.replace('billing-eighti-resolver-v1', 'billing-eighti-resolver-v2')
    assert list(yaml.safe_load_all(retry))[0]['data'] == list(yaml.safe_load_all(old))[0]['data']


def test_eighti_subscription_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-subscription-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-subscription.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_health_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-health-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-health.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_inbox_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-inbox-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-inbox.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']

def test_eighti_peer_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-peer-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-peer.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']



def test_eighti_renew_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/eighti-renew-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-renew.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']



def test_catalog_openapi_grant_batch_is_exact():
    import runpy
    source = ROOT / 'operations/migrations/catalog-openapi-grant-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-openapi-grant.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': runpy.run_path(str(source))['render']()}
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_mailcheck_is_read_only_and_separately_authorized():
    import runpy
    source = ROOT / 'operations/migrations/eighti-mailcheck-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-mailcheck.yaml').read_text())
    assert cm['immutable'] is True
    sql = runpy.run_path(str(source))['render']()
    assert cm['data'] == {'migration.sql': sql}
    assert 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;' in sql
    assert sql.endswith('ROLLBACK;\n')
    assert 'billing-eighti-mailcheck-v1', 'billing-eighti-maildiag-v1' not in (ROOT / 'operations/releases/domain-access.yaml').read_text()
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_eighti_maildiag_is_read_only_and_separately_authorized():
    import runpy
    source = ROOT / 'operations/migrations/eighti-maildiag-v1/release.py'
    cm, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-maildiag.yaml').read_text())
    assert cm['immutable'] is True
    sql = runpy.run_path(str(source))['render']()
    assert cm['data'] == {'migration.sql': sql}
    assert 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;' in sql
    assert sql.endswith('ROLLBACK;\n')
    assert 'billing-eighti-maildiag-v1', 'billing-eighti-maildiag-v1' not in (ROOT / 'operations/releases/domain-access.yaml').read_text()
    _, expected = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    expected['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert job['spec'] == expected['spec']


def test_peer_mesh_pod_is_existing_supplier_pod():
    cm, cron = yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-mesh.yaml').read_text())
    _, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/catalog-migration.yaml').read_text())
    assert cm['immutable'] is True
    assert cm['data'] == {'migration.sql': (ROOT / 'operations/migrations/eighti-mesh-v1/install.sql').read_text()}
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = cm['metadata']['name']
    assert cron['spec']['jobTemplate']['spec'] == job['spec']
    assert cron['spec']['concurrencyPolicy'] == 'Forbid'
