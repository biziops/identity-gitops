"""Consume restricted audited platform_kubectl_exec readbacks. No live calls."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import time

from release import prerequisites

# 8iops/agent-gitops#1539, e0bd523c2c847bb4b0c6f20881ce900b1b89009d.
# Hash the entire reviewed env value, including issuer, JWKS and all pins.
PINS = {
    'eighti-runtime': (
        'app.kubernetes.io/name=eighti-runtime', 'runtime', 'EIGHTI_DIRECTORY_AUTHORITY',
        'ghcr.io/8iops/8i-runtime@sha256:3c7935398f9ffa9d73904b410fa0fe6a5bff0964aca203201439a7c101d26a06',
        'f983185bf28edd3a0e3adfd7bc9bb867214ce989c5fa5b53856f6afeb0b67d5c'),
    'tenant-control-controller': (
        'app=tenant-control-controller', 'controller', 'EIGHTI_CONSUMER_READ_BINDINGS',
        'registry.re8ch.com/image/re8ch-ai-operations@sha256:33114429461904cd07d2e3a4e3f59b2dd7192a3193e25faa8f0aaa6bf99c8706',
        'c1857246ffe049e9bbc4ac4ac25eaa98a23f59f8124678a332c1a22a6634e934'),
}
NS = 'tenant-infrastructure'


def queries():
    commands = {}
    for name, (selector, container, setting, _, _) in PINS.items():
        meta = ['.metadata.namespace', '.metadata.name', '.metadata.uid', '.metadata.deletionTimestamp']
        owner = '.metadata.ownerReferences[?(@.controller==true)].uid'
        c = f'.spec.containers[?(@.name=="{container}")]'
        fields = [c + '.image', c + '.readinessProbe.httpGet.path', c + '.readinessProbe.httpGet.port',
                  c + f'.env[?(@.name=="{setting}")].value']
        status = f'.status.containerStatuses[?(@.name=="{container}")]'
        types = {
            'deployment': (['deployment', name], meta + ['.metadata.generation', '.status.observedGeneration',
                           '.spec.replicas', '.status.replicas', '.status.updatedReplicas', '.status.readyReplicas',
                           '.status.availableReplicas'] + ['.spec.template' + f for f in fields]),
            'rs': (['replicasets', '-l', selector], meta + [owner, '.spec.replicas', '.status.readyReplicas']),
            'pods': (['pods', '-l', selector], meta + [owner, '.status.phase',
                     '.status.conditions[?(@.type=="Ready")].status', status + '.ready', status + '.imageID'] + fields),
        }
        for kind, (args, paths) in types.items():
            row = r'{"\t"}'.join('{' + f + '}' for f in paths)
            if kind != 'deployment':
                row = '{range .items[*]}' + row + r'{"\n"}{end}'
            commands[f'{name}/{kind}'] = ['get', *args, '-n', NS, '-o', 'jsonpath=' + row]
    return commands


def require(condition):
    if not condition:
        raise ValueError('missing, stale or conflicting runtime evidence')


def validate(evidence):
    observed = evidence['observed']
    require(type(observed) is int and 0 <= time.time() - observed <= 300)
    require(evidence['cluster'] == 're8ch' and set(evidence['results']) == set(queries()))
    receipts = set()

    def rows(kind, size):
        result = evidence['results'][name + '/' + kind]
        require(re.fullmatch('[a-zA-Z0-9_-]{8,128}', result['audit']) and result['audit'] not in receipts)
        receipts.add(result['audit'])
        records = [line.split('\t') for line in result['stdout'].splitlines()]
        require(records and all(len(r) == size and r[0] == NS and r[1] and r[2] for r in records))
        return records

    for name, (_, _, _, image, pin) in PINS.items():
        dep, = rows('deployment', 15)
        require(dep[1] == name and not dep[3] and dep[4] == dep[5] and int(dep[4]) > 0)
        require(dep[6:11] == ['1'] * 5 and dep[11:14] == [image, '/readyz', 'http'])
        require(hashlib.sha256(dep[14].encode()).hexdigest() == pin)
        rs, = [r for r in rows('rs', 7) if r[5] != '0']
        require(not rs[3] and rs[4] == dep[2] and rs[5:] == ['1', '1'])
        pod, = rows('pods', 13)
        require(not pod[3] and pod[4] == rs[2] and pod[5:8] == ['Running', 'True', 'true'])
        require(re.search(r'sha256:[0-9a-f]{64}$', pod[8]) and pod[9:] == dep[11:])
    return observed, hashlib.sha256(json.dumps(evidence, sort_keys=True).encode()).hexdigest()


def render(evidence, apply=False):
    observed, receipt = validate(evidence)
    identity, facts = prerequisites('ready')
    return (Path(__file__).with_name('ready.sql').read_text()
            .replace('@identity@', identity).replace('@facts@', facts)
            .replace('@observed@', str(observed)).replace('@receipt@', receipt)
            .replace('@finish@', 'commit;' if apply else 'rollback;'))


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('mode', choices=['queries', 'rehearse', 'apply'])
    mode = cli.parse_args().mode
    print(json.dumps(queries()) if mode == 'queries' else render(json.load(sys.stdin), mode == 'apply'))
