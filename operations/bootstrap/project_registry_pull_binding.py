"""Project an approved opaque GHCR pull binding into the supplier installation.

Run only through the privileged installation bootstrap. Credential material stays
inside the cluster-side process and is never emitted, archived or added to Git.
"""
import base64
import json
import subprocess
import sys

NAMESPACES = ('supabase-billing', 're8ch-bzops')


def project(namespace='supabase-billing'):
    if namespace not in NAMESPACES:
        raise ValueError('namespace is not a reviewed supplier installation')
    target = ['sudo', '-n', 'kubectl', 'get', 'secret', 'biziops-ghcr-pull',
              '-n', namespace, '--ignore-not-found', '-o', 'name']
    if subprocess.check_output(target, text=True).strip():
        print('Supplier pull binding already exists; no credential rotation performed')
        return
    source = json.loads(subprocess.check_output(['sudo', '-n', 'kubectl', 'get',
        'secret', 'ghcr-re8ch', '-n', 'auth', '-o', 'json']))
    if source.get('type') != 'kubernetes.io/dockerconfigjson':
        raise ValueError('approved source has an unexpected binding type')
    config = json.loads(base64.b64decode(source['data']['.dockerconfigjson']))
    auth = config.get('auths', {}).get('ghcr.io')
    if not auth:
        raise ValueError('approved source has no GHCR binding')
    projected = {'apiVersion': 'v1', 'kind': 'Secret',
        'metadata': {'name': 'biziops-ghcr-pull', 'namespace': namespace,
            'labels': {'app.kubernetes.io/part-of': 'biziops'},
            'annotations': {'delivery.biziops.com/binding-source': 'approved-installation-registry-pull'}},
        'type': 'kubernetes.io/dockerconfigjson',
        'data': {'.dockerconfigjson': base64.b64encode(json.dumps({'auths': {'ghcr.io': auth}}).encode()).decode()}}
    subprocess.run(['sudo', '-n', 'kubectl', 'create', '-f', '-'],
                   input=json.dumps(projected).encode(), check=True, stdout=subprocess.DEVNULL)
    print('Supplier installation pull binding projected; credential values not returned')


if __name__ == '__main__':
    project(*sys.argv[1:])
