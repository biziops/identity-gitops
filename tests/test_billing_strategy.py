import copy
import json
from pathlib import Path
import sys
from types import SimpleNamespace

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'operations/releases'))
import billing_strategy as b


@pytest.fixture
def inputs():
    contract = yaml.safe_load((ROOT / 'contracts' / (b.RELEASE + '.yaml')).read_text())
    objects = list(yaml.safe_load_all((ROOT / 'releases' / b.RELEASE / 'resources.yaml').read_text()))
    return contract, objects


class Server:
    def __init__(self, objects, drift=False):
        self.writes = []
        self.dry = []
        self.live = {}
        self.drift = drift
        for item in copy.deepcopy(objects):
            name = item['metadata']['name']
            item['metadata'].update(uid='uid-' + name, generation=1, resourceVersion='123')
            item['spec']['strategy'] = {'type':'Recreate'}
            item['status'] = dict(observedGeneration=1, replicas=1, readyReplicas=1, availableReplicas=1, updatedReplicas=1)
            self.live[name] = item

    def command(self, args, stdin=None):
        if args[1] == 'get':
            return SimpleNamespace(stdout=json.dumps(self.live[args[3]]))
        assert '--dry-run=server' in args and '--force-conflicts' not in args
        obj = json.loads(stdin)
        name = obj['metadata']['name']
        self.dry.append(name)
        if self.drift and len(self.dry) == 3:
            obj['spec']['replicas'] = 2
        return SimpleNamespace(stdout=json.dumps(obj))

    def apply(self, objects, manager, dry_run, force_objects=None):
        assert self.dry == list(b.PINS) and manager == b.MANAGER and not dry_run
        item, = objects
        name = item['metadata']['name']
        previous = self.live[name]
        for key in ['uid','resourceVersion']:
            assert previous['metadata'][key] == item['metadata'][key]
        self.writes.append(name)
        previous['spec'] = item['spec']


def test_exact_existing_three_and_no_replay(inputs):
    server = Server(b.select(*inputs))
    b.run(server, *inputs)
    assert server.dry == list(b.PINS) and not server.writes
    server.dry.clear()
    b.run(server, *inputs, execute=True)
    assert server.writes == list(b.PINS)
    server.dry.clear()
    b.run(server, *inputs, execute=True)
    assert server.writes == list(b.PINS)


def test_reject_drift_before_first_write(inputs):
    server = Server(b.select(*inputs), drift=True)
    with pytest.raises(ValueError, match='non-strategy'):
        b.run(server, *inputs, execute=True)
    assert not server.writes


def test_reject_modified_or_wrong_target(inputs):
    contract, objects = inputs
    selected = b.select(*inputs)
    for rejected in (selected[:-1], selected + selected):
        with pytest.raises(ValueError):
            b.select(contract, rejected)
    selected[0]['spec']['replicas'] = 2
    with pytest.raises(ValueError):
        b.select(contract, selected)
    contract['spec']['target']['namespace'] = 'elsewhere'
    with pytest.raises(ValueError):
        b.select(contract, objects)


class Retired(Server):
    def __init__(self, objects):
        super().__init__(objects)
        for obj in self.live.values():
            obj['metadata']['managedFields'] = [{
                'manager':'kustomize-controller','operation':'Apply','apiVersion':'apps/v1',
                'time':'2026-11-05T12:00:00Z',
                'fieldsV1':{'f:spec':{'f:strategy':{'f:type':{}}}},
            }]

    def command(self, args, stdin=None):
        if args[1] == 'get':
            return super().command(args, stdin)
        if '--force-conflicts' not in args:
            raise b.Rejected(b.CONFLICT)
        return super().command(args[:-1], stdin)

    def apply(self, objects, manager, dry_run, force_objects=None):
        assert force_objects == {b.object_identity(objects[0])}
        super().apply(objects, manager, dry_run)


def test_retired_exact_transfer(inputs):
    server = Retired(b.select(*inputs))
    with pytest.raises(b.Rejected):
        b.run(server, *inputs)
    receipts = b.run(server, *inputs, execute=True, takeover=True)
    assert server.writes == list(b.PINS)
    assert all(r['retiredOwnerTransfer'] for r in receipts)


@pytest.mark.parametrize('key,value', [
    ('manager','new-owner'), ('time','2027-01-01T03:01:02Z'), ('fieldsV1',{}), ('operation','Update'),
])
def test_refuse_ambiguous_owner(inputs, key, value):
    server = Retired(b.select(*inputs))
    list(server.live.values())[-1]['metadata']['managedFields'][0][key] = value
    with pytest.raises(ValueError):
        b.run(server, *inputs, execute=True, takeover=True)
    assert not server.writes


def test_conflict_must_be_exact(inputs):
    live = next(iter(Retired(b.select(*inputs)).live.values()))
    for other in (b.CONFLICT + 's', b.CONFLICT.replace('1 conflict','2 conflicts'),
                  b.CONFLICT.replace('.spec.strategy.type','.spec.template')):
        with pytest.raises(ValueError):
            b.retired(live,b.Rejected(other))
    inputs[0]['spec']['authorization']['forceConflictObjects'] = []
    with pytest.raises(ValueError):
        b.run(Retired(b.select(*inputs)), *inputs, execute=True, takeover=True)
