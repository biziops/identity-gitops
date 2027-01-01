"""Apply only the strategy change to the three pinned, existing REST Deployments."""
import argparse
import copy
import json
import time
from pathlib import Path

import yaml

from ssa_executor import Executor, Store
from unified_bundle import canonical, digest, object_identity

RELEASE = 'identity-access-domain-supabase-billing'
NS = 'supabase-billing'
MANAGER = 're8ch-release/' + RELEASE
PINS = {
    'billing-invocation-rest': 'sha256:9a8451fa94a5640b48a4fb0bb7362df33b7901165a029e00994ae7e5e64c727e',
    'supabase-billing-rest-ro': 'sha256:7cbff736b368023debce8c60ca59e55acfecf293dd88330d522e5742519a83b5',
    'supabase-billing-rest-rw': 'sha256:1633e7856829e72262927033d33328f55d792466391327183bbd0854e8a0b997',
}
STRATEGY = {'type': 'RollingUpdate', 'rollingUpdate': {'maxSurge': 1, 'maxUnavailable': 0}}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def select(contract, objects):
    spec = contract['spec']
    require(contract['metadata']['name'] == RELEASE and
            spec['target'] == {'cluster': 're8ch', 'namespace': NS} and
            spec['authorization']['fieldManager'] == MANAGER and
            not spec['lifecycle']['prune'], 'unexpected billing authority')
    by_id = {object_identity(o): o for o in objects}
    require(len(by_id) == len(objects), 'duplicate object')
    selected = []
    for name, pin in PINS.items():
        obj = by_id.get('apps/Deployment/' + NS + '/' + name)
        require(obj and digest(canonical(obj)) == pin and obj['spec']['strategy'] == STRATEGY,
                'missing or modified REST deployment: ' + name)
        selected.append(copy.deepcopy(obj))
    return selected


def read(executor, name):
    result = executor.command(['kubectl', 'get', 'deployment', name, '-n', NS, '-o', 'json'])
    return json.loads(result.stdout)


def ready(live):
    status = live['status']
    return (live['spec']['replicas'] == 1 and
            status.get('observedGeneration') == live['metadata']['generation'] and
            all(status.get(k) == 1 for k in ('replicas', 'updatedReplicas', 'readyReplicas', 'availableReplicas')))


def verify_delta(before, after):
    expected = dict(before['spec'], strategy=STRATEGY)
    require(after['spec'] == expected, 'would modify non-strategy fields')
    for key in set(before['metadata']) | set(after['metadata']):
        if key not in {'managedFields', 'generation', 'resourceVersion'}:
            require(before['metadata'].get(key) == after['metadata'].get(key), 'metadata drift: ' + key)


def prepare(executor, obj):
    name = obj['metadata']['name']
    live = read(executor, name)
    m = live['metadata']
    require(m['name'] == name and m['namespace'] == NS and m['uid'] and m['resourceVersion']
            and not m.get('deletionTimestamp') and ready(live), 'unhealthy or missing target: ' + name)
    require(live['spec']['strategy'] in ({'type': 'Recreate'}, STRATEGY), 'unexpected prior strategy')
    obj['metadata'].update(uid=m['uid'], resourceVersion=m['resourceVersion'])
    # Preserve existing manager-owned audit fields. The SSA preview must match on all metadata.
    annotations = {k: v for k, v in m.get('annotations', {}).items() if k in
                   {'delivery.re8ch.com/release-id', 'delivery.re8ch.com/operation-id'}}
    if annotations:
        obj['metadata']['annotations'] = annotations
    result = executor.command(['kubectl', 'apply', '--server-side', '--dry-run=server',
                               '--field-manager=' + MANAGER, '-f', '-', '-o', 'json'], json.dumps(obj))
    verify_delta(live, json.loads(result.stdout))
    return live


def run(executor, contract, objects, execute=False):
    checked = [(obj, prepare(executor, obj)) for obj in select(contract, objects)]
    receipt = []
    for obj, before in checked:
        name = obj['metadata']['name']
        live = before
        if execute:
            if before['spec']['strategy'] != STRATEGY:
                # Never rebind the resourceVersion after the exact server-side preview.
                executor.apply([obj], MANAGER, dry_run=False)
            for _ in range(20):
                live = read(executor, name)
                verify_delta(before, live)
                if ready(live):
                    break
                time.sleep(2)
            require(ready(live), 'rollout observation timed out: ' + name)
        receipt.append(dict(name=name, uid=live['metadata']['uid'], generation=live['metadata']['generation'],
                            strategy=live['spec']['strategy'], templateDigest=digest(canonical(live['spec']['template']))))
    return receipt


def publish(contract, operation, bundle, root):
    executor = Executor()
    executor.apply_only = True
    store = Store(root, RELEASE)
    with store.lock():
        manifest, objects, _ = executor.validate(contract, operation, bundle, store)
        require(operation['releaseId'] == RELEASE and operation['action'] == 'reconcile'
                and not operation.get('forceConflictObjects')
                and manifest['inventoryDigest'] == contract['spec']['inventory']['digest'],
                'expected unforced signed billing bundle')
        executor.verify_signature(operation)
        return dict(releaseId=RELEASE, digest=operation['bundle']['digest'], domainAccepted=False,
                    deployments=run(executor, contract, objects, execute=True))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    for arg in ('contract', 'operation', 'bundle', 'root'):
        parser.add_argument('--' + arg, type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(publish(yaml.safe_load(args.contract.read_text()), json.loads(args.operation.read_text()),
                             args.bundle, args.root)))
