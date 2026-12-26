"""Exact owner-authorized retirement inside the bounded cloud writer transaction.

Foreign SSA fields must be explicitly removed; omitting them cannot retire a
Helm-owned mount. No database, Secret, PVC or persistent volume is a target.
"""
import argparse
import json
from pathlib import Path
import subprocess
import yaml

PAYMENTS = 'identity-access-domain-payments'
METERING = 'identity-access-domain-observability-ai'
RETIREMENTS = {
    PAYMENTS: [('payments', 'deployments.apps', 'hyperswitch-hyperswitch-server'), ('payments', 'deployments.apps', 'hyperswitch-control-center'), ('payments', 'deployments.apps', 'hyperswitch-superposition'), ('payments', 'statefulsets.apps', 'hyperswitch-redis-replicas'), ('payments', 'statefulsets.apps', 'hyperswitch-redis-master'), ('payments', 'services', 'hyperswitch-hyperswitch-server'), ('payments', 'services', 'hyperswitch-control-center'), ('payments', 'services', 'hyperswitch-superposition'), ('payments', 'services', 'hyperswitch-redis-master'), ('payments', 'services', 'hyperswitch-redis-replicas'), ('payments', 'services', 'hyperswitch-redis-headless'), ('payments', 'configmaps', 'hyperswitch-redis-scripts'), ('payments', 'configmaps', 'hyperswitch-redis-health'), ('payments', 'configmaps', 'hyperswitch-redis-configuration')],
    METERING: [('default', 'deployments.apps', 'birfucate-metering')],
}
HISTORICAL_JOBS = {'payments': ['commerce-wechat-reconcile-29949365', 'commerce-wechat-reconcile-29950220', 'hyperswitch-bootstrap-admin-v10', 'hyperswitch-bootstrap-admin-v11', 'hyperswitch-bootstrap-admin-v12', 'hyperswitch-bootstrap-admin-v13', 'hyperswitch-superposition-schema-v0-112-0-v4', 'hyperswitch-superposition-schema-v0-112-0-v5'], 'supabase-billing': ['biziops-invocation-rotation-verify-v1', 'tenant-invocation-credential-rotator-29948657', 'tenant-invocation-credential-rotator-29949377', 'tenant-invocation-credential-rotator-29950097']}
for namespace, names in HISTORICAL_JOBS.items():
    RETIREMENTS.setdefault('identity-access-domain-' + namespace, []).extend(
        (namespace, 'jobs.batch', name) for name in names)
RETIREMENTS[PAYMENTS].extend(('payments','configmaps', name) for name in [
    'hyperswitch-superposition-schema','hyperswitch-superposition-seed'])


def read(namespace, kind, name):
    raw = subprocess.check_output(['kubectl', 'get', kind, name, '-n', namespace,
                                   '--ignore-not-found', '-o', 'json'], text=True)
    return json.loads(raw) if raw.strip() else None


def detach_patch(deployment):
    spec = deployment['spec']['template']['spec']
    operations = []
    for index, container in enumerate(spec['containers']):
        for mount in reversed(range(len(container.get('volumeMounts', [])))):
            if container['volumeMounts'][mount]['name'] == 'superposition-seed':
                operations.append({'op': 'remove', 'path': f'/spec/template/spec/containers/{index}/volumeMounts/{mount}'})
    for index in reversed(range(len(spec.get('volumes', [])))):
        if spec['volumes'][index]['name'] == 'superposition-seed':
            operations.append({'op': 'remove', 'path': f'/spec/template/spec/volumes/{index}'})
    if not operations:
        return []
    return [{'op': 'test', 'path': '/metadata/uid', 'value': deployment['metadata']['uid']},
            {'op': 'test', 'path': '/metadata/resourceVersion', 'value': deployment['metadata']['resourceVersion']}] + operations


def retire(release):
    if release == PAYMENTS:
        registry = read('payments', 'deployment', 'nuclio-payment-registry-api')
        if registry:
            patch = []
            for index, container in enumerate(registry['spec']['template']['spec']['containers']):
                for field in reversed(range(len(container.get('env', [])))):
                    if container['env'][field]['name'].startswith('HYPERSWITCH_'):
                        patch.append({'op': 'remove', 'path': f'/spec/template/spec/containers/{index}/env/{field}'})
            if patch:
                patch = [{'op':'test','path':'/metadata/uid','value':registry['metadata']['uid']},
                         {'op':'test','path':'/metadata/resourceVersion','value':registry['metadata']['resourceVersion']}] + patch
                subprocess.run(['kubectl','patch','deployment','nuclio-payment-registry-api','-n','payments',
                    '--type=json','-p',json.dumps(patch)],check=True,stdout=subprocess.DEVNULL)
    for namespace, kind, name in RETIREMENTS.get(release, []):
        current = read(namespace, kind, name)
        if not current:
            continue
        if release == METERING:
            if current.get('status', {}).get('readyReplicas', 0):
                raise ValueError('legacy metering became active; verify consumers before retirement')
            active = read('observability-ai', 'deployment', 'birfucate-metering')
            if not active or active.get('status', {}).get('readyReplicas', 0) < 1:
                raise ValueError('owned metering must be ready before retiring its inactive duplicate')
        if kind == 'statefulsets.apps':
            if current['spec'].get('persistentVolumeClaimRetentionPolicy', {}).get('whenDeleted', 'Retain') != 'Retain':
                raise ValueError('retirement must retain persistent claims')
        if kind == 'jobs.batch' and current.get('status', {}).get('active', 0):
            raise ValueError('historical job became active; refuse deletion')
        prefix = '/apis/batch/v1' if kind.endswith('.batch') else '/apis/apps/v1' if kind.endswith('.apps') else '/api/v1'
        plural = kind.split('.')[0]
        url = f'{prefix}/namespaces/{namespace}/{plural}/{name}'
        body = {'apiVersion': 'v1', 'kind': 'DeleteOptions', 'propagationPolicy': 'Background',
                'preconditions': {key: current['metadata'][key] for key in ['uid', 'resourceVersion']}}
        subprocess.run(['kubectl', 'delete', '--raw', url, '-f', '-'],
                       input=json.dumps(body).encode(), check=True, stdout=subprocess.DEVNULL)
    print(json.dumps({'releaseId': release, 'retirement': 'completed', 'persistentData': 'untouched'}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--contract', type=Path, required=True)
    args = parser.parse_args()
    contract = yaml.safe_load(args.contract.read_text())
    release = contract['metadata']['name']
    if release in RETIREMENTS:
        expected = release.removeprefix('identity-access-domain-')
        if contract['spec']['target'] != {'cluster': 're8ch', 'namespace': expected}:
            raise ValueError('retirement differs from the exact reviewed service target')
        if contract['spec']['provenance']['repository'] != 'biziops/identity-gitops':
            raise ValueError('retirement requires the supplier authority')
    retire(release)
