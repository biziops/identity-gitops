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


@pytest.mark.parametrize('namespace,count', [('payments', 20)])
def test_transfer_uses_accepted_payload_without_new_routes_or_jobs(namespace, count):
    transfer = json.loads((ROOT / 'operations/releases/authority-transfers.json').read_text())[namespace]
    original = (ROOT / transfer['sourcePath']).read_bytes()
    assert 'sha256:' + hashlib.sha256(original).hexdigest() == transfer['sourceDigest']
    source = list(yaml.safe_load_all(original))
    target = list(yaml.safe_load_all((ROOT / f'releases/identity-access-domain-{namespace}/resources.yaml').read_text()))
    identity = lambda obj: (obj['apiVersion'], obj['kind'], obj['metadata']['namespace'], obj['metadata']['name'])
    source_objects = {identity(obj): obj for obj in source}
    target_objects = {identity(obj): obj for obj in target}
    expected = {key for key in source_objects if not key[3].startswith('hyperswitch') and key[3] not in {'re8ch-catalog','re8ch-catalog-public'}}
    expected |= {('apps/v1','Deployment','payments','commerce-api'),('batch/v1','CronJob','payments','commerce-wechat-reconcile')}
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
            expected_object["spec"]["strategy"]["rollingUpdate"] = {"maxSurge": 1, "maxUnavailable": 0}
            expected_object["spec"]["template"]["spec"]["containers"][0]["image"] = "ghcr.io/biziops/pg-billing@sha256:97fd9d76b2a646c42d011cef44f539fabb295278729b6f9f7987ee2a8c05d946"
            expected_object["spec"]["template"]["spec"]["imagePullSecrets"].insert(0, {"name":"ghcr-re8ch"})
            for c in expected_object['spec']['template']['spec']['containers']:c['env']=[e for e in c.get('env',[]) if not e['name'].startswith('HYPERSWITCH_')]
            software_env = expected_object['spec']['template']['spec']['containers'][0]['env']
            fixed = {'LIVE_CHECKOUT': 'disabled', 'USAGE_CHECKOUT': 'disabled', 'SANDBOX_CHECKOUT': 'disabled'}
            software_env.extend({'name': 'SOFTWARE_' + k, 'value': v} for k,v in fixed.items())
            provider_keys = {'siren-stripe-live': ['STRIPE_RESTRICTED_KEY', 'STRIPE_SIGNING_SECRET', 'USAGE_STRIPE_SIGNING_SECRET'], 'siren-paypal-live': ['PAYPAL_CLIENT_ID', 'PAYPAL_CLIENT_SECRET']}
            for secret, keys in provider_keys.items():
                software_env.extend({'name': 'SOFTWARE_' + k, 'valueFrom': {'secretKeyRef': {
                    'name': secret, 'key': k, 'optional': True
                }}} for k in keys)
            import sys
            sys.path.insert(0, str(ROOT / "operations/releases"))
            import siren_profile
            env, profile = siren_profile.resolve(current["spec"]["template"]["spec"]["containers"][0]["env"])
            assert env == software_env
            expected_object["spec"]["template"]["spec"]["containers"][0]["env"] = siren_profile.settings(env, profile)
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
        assert contract['lifecycle']['prune'] is False
        assert not any(name.startswith('hyperswitch') for name in {obj['metadata']['name'] for obj in target})
        assert all('PersistentVolumeClaim' not in item for item in contract['lifecycle']['deletionAllowlist'])
    else:
        assert contract['lifecycle']['prune'] is False
