"""Apply only the strategy change to the three pinned, existing REST Deployments."""
import argparse
import copy
from datetime import datetime, timezone
import json
import time
from pathlib import Path

import yaml

from ssa_executor import Executor, Rejected, Store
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
    result = executor.command(['kubectl', 'get', 'deployment', name, '-n', NS, '-o', 'json', '--show-managed-fields'])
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


AUTHORIZED = sorted('apps/Deployment/' + NS + '/' + name for name in PINS)
CONFLICT = 'error: Apply failed with 1 conflict: conflict with "kustomize-controller": .spec.strategy.type'


def retired(live, conflict):
    require(str(conflict).partition('\n')[0] == CONFLICT, 'not the single retired strategy conflict')
    owners = [e for e in live['metadata'].get('managedFields', [])
              if e.get('manager') == 'kustomize-controller' and not e.get('subresource')]
    require(len(owners) == 1 and live['spec']['strategy'] == {'type':'Recreate'},
            'missing or ambiguous retired owner')
    owner = owners[0]
    require(owner.get('operation') == 'Apply' and owner.get('apiVersion') == 'apps/v1'
            and 'f:type' in owner.get('fieldsV1', {}).get('f:spec', {}).get('f:strategy', {}),
            'strategy ownership not proven')
    # re8ch/service-backend#3824 records removal of Flux controllers and CRDs.
    last = datetime.fromisoformat(owner['time'].replace('Z', '+00:00'))
    require(last < datetime(2026, 12, 3, tzinfo=timezone.utc), 'owner active after retirement')


def prepare(executor, obj, takeover):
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
    command = ['kubectl', 'apply', '--server-side', '--dry-run=server',
               '--field-manager=' + MANAGER, '-f', '-', '-o', 'json']
    forced = False
    try:
        result = executor.command(command, json.dumps(obj))
    except Rejected as conflict:
        if not takeover:
            raise
        retired(live, conflict)
        result = executor.command(command + ['--force-conflicts'], json.dumps(obj))
        forced = True
    verify_delta(live, json.loads(result.stdout))
    return live, forced


def run(executor, contract, objects, execute=False, takeover=False):
    if takeover:
        allowed = contract['spec']['authorization'].get('forceConflictObjects', [])
        require(set(AUTHORIZED).issubset(allowed), 'unauthorized strategy transfer')
    checked = [(obj, *prepare(executor, obj, takeover)) for obj in select(contract, objects)]
    receipt = []
    for obj, before, forced in checked:
        name = obj['metadata']['name']
        live = before
        if execute:
            if before['spec']['strategy'] != STRATEGY:
                # Never rebind the resourceVersion after the exact server-side preview.
                executor.apply([obj], MANAGER, dry_run=False,
                               force_objects={object_identity(obj)} if forced else set())
            for _ in range(20):
                live = read(executor, name)
                verify_delta(before, live)
                if ready(live):
                    break
                time.sleep(2)
            require(ready(live), 'rollout observation timed out: ' + name)
        receipt.append(dict(name=name, retiredOwnerTransfer=forced, uid=live['metadata']['uid'], generation=live['metadata']['generation'],
                            strategy=live['spec']['strategy'], templateDigest=digest(canonical(live['spec']['template']))))
    return receipt


def publish(contract, operation, bundle, root):
    executor = Executor()
    executor.apply_only = True
    store = Store(root, RELEASE)
    with store.lock():
        manifest, objects, _ = executor.validate(contract, operation, bundle, store)
        takeover = operation['action'] == 'force-reconcile'
        require(operation['releaseId'] == RELEASE and operation['action'] in ('reconcile', 'force-reconcile')
                and operation.get('forceConflictObjects', []) == (AUTHORIZED if takeover else [])
                and manifest['inventoryDigest'] == contract['spec']['inventory']['digest'],
                'expected exact signed billing scope')
        executor.verify_signature(operation)
        return dict(releaseId=RELEASE, digest=operation['bundle']['digest'], domainAccepted=False,
                    deployments=run(executor, contract, objects, execute=True, takeover=takeover))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    for arg in ('contract', 'operation', 'bundle', 'root'):
        parser.add_argument('--' + arg, type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(publish(yaml.safe_load(args.contract.read_text()), json.loads(args.operation.read_text()),
                             args.bundle, args.root)))
