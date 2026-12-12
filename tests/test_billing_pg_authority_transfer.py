import hashlib
import json
from pathlib import Path
import yaml
import pytest

ROOT = Path(__file__).resolve().parents[1]
HYPERSWITCH_RETIREMENTS = {
    ('apps/v1', 'Deployment', 'payments', 'hyperswitch-web'),
    ('v1', 'ConfigMap', 'payments', 'hyperswitch-superposition-schema'),
    ('v1', 'ConfigMap', 'payments', 'hyperswitch-superposition-seed'),
    ('v1', 'Service', 'payments', 'hyperswitch-web'),
    ('gateway.networking.k8s.io/v1', 'HTTPRoute', 'payments', 'hyperswitch-control-center-public'),
    ('gateway.networking.k8s.io/v1', 'HTTPRoute', 'payments', 'hyperswitch-router-public'),
    ('gateway.networking.k8s.io/v1', 'HTTPRoute', 'payments', 'hyperswitch-web-public'),
}
BILLING_MIGRATION_SUPPORT = {
    ('v1', 'ConfigMap', 'supabase-pg-re8ch', 'supabase-billing-org-cluster-bindings-v1'),
    ('v1', 'ConfigMap', 'supabase-pg-re8ch', 'supabase-billing-tool-publication-authority-v1'),
    ('v1', 'ServiceAccount', 'supabase-pg-re8ch', 'supabase-billing-schema-migrator'),
    ('cilium.io/v2', 'CiliumNetworkPolicy', 'supabase-pg-re8ch', 'supabase-billing-schema-migrator'),
    ('v1', 'ConfigMap', 'supabase-pg-re8ch', 'supabase-billing-dynamic-mcp-catalog-v2'),
    ('batch/v1', 'Job', 'supabase-pg-re8ch', 'supabase-billing-dynamic-mcp-catalog-v2'),
}
PG_RE8CH_KONG_AUTHORITY = {
    ('apps/v1', 'Deployment', 'supabase-pg-re8ch', 'supabase-kong'),
    ('v1', 'ConfigMap', 'supabase-pg-re8ch', 'supabase-kong-config'),
}


@pytest.mark.parametrize('namespace,count', [('payments', 26), ('supabase-pg-re8ch', 9)])
def test_transfer_uses_accepted_payload_without_new_routes_or_jobs(namespace, count):
    transfer = json.loads((ROOT / 'operations/releases/authority-transfers.json').read_text())[namespace]
    original = (ROOT / transfer['sourcePath']).read_bytes()
    assert 'sha256:' + hashlib.sha256(original).hexdigest() == transfer['sourceDigest']
    source = list(yaml.safe_load_all(original))
    target = list(yaml.safe_load_all((ROOT / f'releases/identity-access-domain-{namespace}/resources.yaml').read_text()))
    identity = lambda obj: (obj['apiVersion'], obj['kind'], obj['metadata']['namespace'], obj['metadata']['name'])
    source_objects = {identity(obj): obj for obj in source}
    target_objects = {identity(obj): obj for obj in target}
    expected = set(source_objects) - (HYPERSWITCH_RETIREMENTS if namespace == 'payments' else set())
    if namespace == 'supabase-pg-re8ch':
        expected |= BILLING_MIGRATION_SUPPORT | PG_RE8CH_KONG_AUTHORITY
    if namespace == 'payments':
        expected |= {('apps/v1', 'Deployment', 'payments', name) for name in ['commerce-api', 'hyperswitch-control-center', 'hyperswitch-hyperswitch-server']}
        expected.add(('batch/v1', 'CronJob', 'payments', 'commerce-wechat-reconcile'))
    assert target_objects.keys() == expected
    read_routes = {'commerce-db-ro': ('/commerce/v1', 'commerce-api'),
                   'payment-postgrest-ro': ('/payment/v1', 'nuclio-payment-registry-api')}
    for key, original in source_objects.items():
        if key not in expected:
            continue
        current = target_objects[key]
        if namespace == "payments" and key[3] == "nuclio-payment-registry-api" and key[1] == "Deployment":
            import copy
            expected_object = copy.deepcopy(original)
            expected_object["spec"]["template"]["spec"]["containers"][0]["readinessProbe"]["httpGet"]["path"] = "/v1/healthz"
            expected_object["spec"]["template"]["spec"]["containers"][0]["image"] = "ghcr.io/biziops/pg-billing@sha256:eff1a7f941ee1b5a71a1cfd774ba3fa390955bbf5d492dea289500be90da0b9a"
            expected_object["spec"]["template"]["spec"]["imagePullSecrets"].insert(0, {"name":"ghcr-re8ch"})
            assert current == expected_object
        else:
            assert current == original
        if namespace == 'payments' and key[1] == 'HTTPRoute' and key[3] in read_routes:
            prefix, service = read_routes[key[3]]
            assert current['spec']['rules'][0]['backendRefs'] == [{'name': service, 'port': 8080}]
            assert {match['method'] for match in current['spec']['rules'][0]['matches']} == {'GET', 'HEAD', 'OPTIONS'}
            assert all(match['path'] == {'type': 'PathPrefix', 'value': prefix}
                       for match in current['spec']['rules'][0]['matches'])
        elif namespace == 'payments' and key[1] == 'HTTPRoute' and key[3] == 'payment-postgrest-rw':
            assert current['spec']['rules'][0]['backendRefs'] == [{'name': 'nuclio-payment-registry-api', 'port': 8080}]
            matches = current['spec']['rules'][0]['matches']
            assert {(match['method'], match['path']['value']) for match in matches} == {
                (method, '/payment/v1/credits/' + suffix)
                for method in ('POST', 'OPTIONS')
                for suffix in ('wallets', 'services', 'service-prices')
            }
            assert all(match['path']['type'] == 'Exact' for match in matches)
    assert len(target) == count
    assert not {'Secret', 'Role', 'RoleBinding'} & {obj['kind'] for obj in target}
    if namespace == 'supabase-pg-re8ch':
        assert {obj['metadata']['name'] for obj in target if obj['kind'] == 'Job'} == {
            'supabase-billing-dynamic-mcp-catalog-v2'
        }
    else:
        assert not {obj['kind'] for obj in target} & {'Job'}
    contract = yaml.safe_load((ROOT / f'contracts/identity-access-domain-{namespace}.yaml').read_text())['spec']
    assert contract['authorization']['fieldManager'] == transfer['fieldManager']
    if namespace == 'payments':
        assert set(contract['authorization']['forceConflictObjects']) == {('core' if x['apiVersion']=='v1' else x['apiVersion'].split('/')[0])+'/'+x['kind']+'/'+x['metadata']['namespace']+'/'+x['metadata']['name'] for x in target if x['kind'] not in {'Namespace','CustomResourceDefinition','PersistentVolume','PersistentVolumeClaim','StorageClass'}}
    else:
        assert contract['authorization']['forceConflictObjects'] == []
    assert contract['authorization']['requireExisting'] is (namespace != 'payments')
    if namespace == 'payments':
        assert contract['lifecycle']['prune'] is True
        assert set(contract['lifecycle']['deletionAllowlist']) == {
            ('core' if api == 'v1' else api.split('/')[0]) + f'/{kind}/{ns}/{name}'
            for api,kind,ns,name in (HYPERSWITCH_RETIREMENTS | {('apps/v1','Deployment','payments','hyperswitch-superposition'),('v1','Service','payments','hyperswitch-superposition')})
        }
        assert 'hyperswitch-superposition-local-key' in contract['authorization']['objectNames']
        assert all('PersistentVolumeClaim' not in item for item in contract['lifecycle']['deletionAllowlist'])
    else:
        assert contract['lifecycle']['prune'] is False


def test_billing_migration_jobs_remain_native_flux_owned():
    rendered = list(yaml.safe_load_all(
        (ROOT / 'clusters/re8ch/billing-runtime-authority-migrations.yaml').read_text()
    ))
    jobs = {obj['metadata']['name'] for obj in rendered if obj['kind'] == 'Job'}
    assert jobs == {
        'supabase-billing-org-cluster-bindings-v1',
        'supabase-billing-tool-publication-authority-v1',
        'supabase-billing-dynamic-mcp-catalog-v2',
    }
    cohort = json.loads((ROOT / 'operations/releases/domain-cohort.json').read_text())
    deferred = {item['identity']: item['reason'] for item in cohort['deferred']}
    for name in jobs - {'supabase-billing-dynamic-mcp-catalog-v2'}:
        assert deferred[f'batch/Job/supabase-pg-re8ch/{name}'] == 'one-shot-job-platform-owned'
    assert 'batch/Job/supabase-pg-re8ch/supabase-billing-dynamic-mcp-catalog-v2' not in deferred


def test_billing_release_executor_bootstrap_covers_exact_schema_migrator_policy():
    access = list(yaml.safe_load_all(
        (ROOT / 'operations/releases/domain-access.yaml').read_text()
    ))
    role = next(
        obj for obj in access
        if obj.get('kind') == 'Role'
        and obj['metadata'].get('namespace') == 'supabase-pg-re8ch'
        and obj['metadata']['name'] == 'identity-access-domain-supabase-pg-re8ch'
    )
    binding = next(
        obj for obj in access
        if obj.get('kind') == 'RoleBinding'
        and obj['metadata'].get('namespace') == 'supabase-pg-re8ch'
        and obj['metadata']['name'] == 'identity-access-domain-supabase-pg-re8ch'
    )

    assert {
        'apiGroups': ['cilium.io'],
        'resources': ['ciliumnetworkpolicies'],
        'resourceNames': ['supabase-billing-schema-migrator'],
        'verbs': ['get', 'patch', 'update'],
    } in role['rules']
    assert {
        'apiGroups': ['batch'],
        'resources': ['jobs'],
        'resourceNames': ['supabase-billing-dynamic-mcp-catalog-v2'],
        'verbs': ['get', 'patch', 'update'],
    } in role['rules']
    assert binding['roleRef'] == {
        'apiGroup': 'rbac.authorization.k8s.io',
        'kind': 'Role',
        'name': role['metadata']['name'],
    }
    assert binding['subjects'] == [{
        'apiGroup': 'rbac.authorization.k8s.io',
        'kind': 'Group',
        'name': 're8ch:release-executor:identity-access',
    }]
