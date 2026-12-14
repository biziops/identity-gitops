"""Render the livehook workload and per-customer install bundles.

deploy/livehook.yaml  generic workload: code ConfigMap, Deployment, Service.
install/<id>.yaml     everything one customer applies: deploy/*.yaml plus its
                      livehook-config ConfigMap, optional scheduling and route,
                      from install/<id>.json.

`python3 customers/livehook/render.py --check` fails when a file is stale.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
NAMESPACE = 'biziops-livehook'
# Same pinned stock image the RE8CH metering collector already runs.
IMAGE = 'python:3.13-alpine@sha256:540c7d91f98ff6880174c40e99067bf5941eb54d818a7a5e094d188b196a934d'
CODE = ('ed25519.py', 'report.py', 'livehook.py')
LABELS = {'app.kubernetes.io/name': 'biziops-livehook', 'app.kubernetes.io/part-of': 'biziops-customer-status'}


def workload() -> list[dict]:
    code = {'apiVersion': 'v1', 'kind': 'ConfigMap',
            'metadata': {'name': 'livehook-code', 'namespace': NAMESPACE, 'labels': LABELS},
            'data': {name: (HERE / name).read_text() for name in CODE}}
    container = {
        'name': 'livehook', 'image': IMAGE, 'imagePullPolicy': 'IfNotPresent',
        'command': ['python3', '/opt/livehook/livehook.py'],
        'env': [{'name': 'PYTHONDONTWRITEBYTECODE', 'value': '1'}],
        'envFrom': [{'configMapRef': {'name': 'livehook-config'}}],
        'ports': [{'name': 'http', 'containerPort': 8080}],
        'readinessProbe': {'httpGet': {'path': '/healthz', 'port': 'http'}, 'periodSeconds': 30},
        'livenessProbe': {'httpGet': {'path': '/healthz', 'port': 'http'}, 'periodSeconds': 60},
        'securityContext': {'allowPrivilegeEscalation': False, 'readOnlyRootFilesystem': True,
                            'capabilities': {'drop': ['ALL']}},
        'resources': {'requests': {'cpu': '5m', 'memory': '24Mi'}, 'limits': {'cpu': '200m', 'memory': '96Mi'}},
        'volumeMounts': [{'name': 'code', 'mountPath': '/opt/livehook', 'readOnly': True}]}
    deployment = {
        'apiVersion': 'apps/v1', 'kind': 'Deployment',
        'metadata': {'name': 'livehook', 'namespace': NAMESPACE, 'labels': LABELS},
        'spec': {'replicas': 1, 'selector': {'matchLabels': LABELS},
                 'template': {'metadata': {'labels': LABELS, 'annotations': {
                     'biziops.github.io/usage-disclosure': 'https://github.com/biziops/identity-gitops/blob/main/customers/USAGE.md'}},
                     'spec': {'serviceAccountName': 'livehook', 'enableServiceLinks': False,
                              'securityContext': {'runAsNonRoot': True, 'runAsUser': 65532, 'runAsGroup': 65532,
                                                  'seccompProfile': {'type': 'RuntimeDefault'}},
                              'containers': [container],
                              'volumes': [{'name': 'code', 'configMap': {'name': 'livehook-code', 'defaultMode': 0o444}}]}}}}
    service = {'apiVersion': 'v1', 'kind': 'Service',
               'metadata': {'name': 'livehook', 'namespace': NAMESPACE, 'labels': LABELS},
               'spec': {'selector': LABELS, 'ports': [{'name': 'http', 'port': 8080, 'targetPort': 'http'}]}}
    return [code, deployment, service]


def install(spec: dict) -> list[dict]:
    docs = [d for name in ('rbac.yaml', 'state-reader.yaml')
            for d in yaml.safe_load_all((HERE / 'deploy' / name).read_text()) if d]
    states = {(d['metadata']['namespace'], d['rules'][0]['resourceNames'][0]) for d in docs if d['kind'] == 'Role'
              and d['metadata']['name'] == 'biziops-livehook-state'}
    declared = {(ns, 'ssa-state-' + rel) for ns, rel in (item.split('/', 1) for item in spec['releases'])}
    if declared != states:
        raise ValueError('install releases differ from deploy/state-reader.yaml grants')
    docs.append({'apiVersion': 'v1', 'kind': 'ConfigMap',
                 'metadata': {'name': 'livehook-config', 'namespace': NAMESPACE, 'labels': LABELS},
                 'data': {'CUSTOMER': spec['customer'], 'RELEASES': ','.join(spec['releases'])}})
    for d in workload():
        if d['kind'] == 'Deployment' and spec.get('nodeSelector'):
            d['spec']['template']['spec']['nodeSelector'] = spec['nodeSelector']
        docs.append(d)
    route = spec.get('route')
    if route:
        rules = [{'matches': [{'method': 'GET', 'path': {'type': 'Exact', 'value': route['pathPrefix'] + leaf}}],
                  'filters': [{'type': 'URLRewrite', 'urlRewrite': {'path': {'type': 'ReplaceFullPath', 'replaceFullPath': leaf}}}],
                  'backendRefs': [{'name': 'livehook', 'port': 8080}]} for leaf in ('/status.json', '/public-key')]
        docs.append({'apiVersion': 'gateway.networking.k8s.io/v1', 'kind': 'HTTPRoute',
                     'metadata': {'name': 'livehook', 'namespace': NAMESPACE, 'labels': LABELS},
                     'spec': {'parentRefs': [route['parentRef']], 'hostnames': [route['hostname']], 'rules': rules}})
    return docs


class _Dumper(yaml.SafeDumper):
    pass


_Dumper.add_representer(str, lambda dumper, value: dumper.represent_scalar(
    'tag:yaml.org,2002:str', value, style='|' if '\n' in value else None))


def dump(docs: list[dict], header: str) -> str:
    return header + yaml.dump_all(docs, Dumper=_Dumper, sort_keys=False, explicit_start=True, width=1000)


def outputs() -> dict[Path, str]:
    files = {HERE / 'deploy/livehook.yaml': dump(workload(), '# Generated by customers/livehook/render.py; edit the sources.\n')}
    for spec_path in sorted((HERE / 'install').glob('*.json')):
        spec = json.loads(spec_path.read_text())
        files[spec_path.with_suffix('.yaml')] = dump(install(spec), (
            f'# Generated by customers/livehook/render.py from {spec_path.name}.\n'
            f'# Complete livehook install for customer {spec["customer"]}; apply once as its cluster admin.\n'))
    return files


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    stale = []
    for path, text in outputs().items():
        if args.check:
            if not path.exists() or path.read_text() != text:
                stale.append(str(path.relative_to(HERE.parents[1])))
        else:
            path.write_text(text)
    if stale:
        print('stale livehook manifests: ' + ', '.join(stale) + '; run python3 customers/livehook/render.py', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
