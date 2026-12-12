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
    PAYMENTS: [('payments', 'deployments.apps', 'hyperswitch-superposition'),
               ('payments', 'services', 'hyperswitch-superposition')],
    METERING: [('default', 'deployments.apps', 'birfucate-metering')],
}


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
        router = read('payments', 'deployment', 'hyperswitch-hyperswitch-server')
        if router and (patch := detach_patch(router)):
            subprocess.run(['kubectl', 'patch', 'deployment', 'hyperswitch-hyperswitch-server',
                '-n', 'payments', '--type=json', '-p', json.dumps(patch)], check=True,
                stdout=subprocess.DEVNULL)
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
        prefix = '/apis/apps/v1' if kind == 'deployments.apps' else '/api/v1'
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
        expected = 'payments' if release == PAYMENTS else 'observability-ai'
        if contract['spec']['target'] != {'cluster': 're8ch', 'namespace': expected}:
            raise ValueError('retirement differs from the exact reviewed service target')
        if contract['spec']['provenance']['repository'] != 'biziops/identity-gitops':
            raise ValueError('retirement requires the supplier authority')
    retire(release)
