import base64
import datetime as dt
import importlib.util
import json
import sys
from pathlib import Path

import pytest
import yaml
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'customers/livehook'))
import report  # noqa: E402

spec = importlib.util.spec_from_file_location('deployment_badges', ROOT / 'operations/customers/deployment_badges.py')
badges = importlib.util.module_from_spec(spec)
spec.loader.exec_module(badges)

NOW = dt.datetime(2026, 12, 14, 12, 30, tzinfo=dt.timezone.utc)
KEY = Ed25519PrivateKey.generate()
PUBLIC = base64.b64encode(KEY.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
STATE = {'appliedDigest': 'sha256:' + 'a' * 64, 'updatedAt': '2026-12-14T09:12:44+00:00', 'blocked': False,
         'inventory': ['secret/topology'], 'objectRefs': [{'name': 'private'}]}
NODES = [{'metadata': {'name': f'node-{i}'}} for i in range(5)]


def sample(states=None):
    return report.summarize('acme', {'gitVersion': 'v1.33.4+k3s1'}, NODES,
                            states if states is not None else [STATE, STATE], NOW)


def test_summary_is_coarse_and_drops_raw_objects():
    value = sample()
    assert value['native'] == {'outcome': 'applied', 'releases': 2, 'appliedHour': '2026-12-14T09:00Z'}
    assert value['kubernetes'] == {'minor': '1.33', 'distribution': 'k3s'}
    assert value['scale'] == {'nodes': '4-10'}
    text = json.dumps(value)
    assert 'node-' not in text and 'private' not in text and 'topology' not in text and 'aaaa' not in text


def test_missing_or_blocked_release_is_not_success():
    assert sample([STATE, None])['native']['outcome'] == 'incomplete'
    assert sample([STATE, dict(STATE, blocked=True)])['native']['outcome'] == 'blocked'


def test_signed_roundtrip_and_tamper_rejection():
    envelope = report.sign(sample(), KEY)
    assert report.verify(envelope, 'acme', PUBLIC, NOW, 24)['customer'] == 'acme'
    forged = dict(sample(), version='suite+evil000')
    tampered = dict(envelope, payload=base64.b64encode(json.dumps(forged).encode()).decode())
    with pytest.raises(Exception):
        report.verify(tampered, 'acme', PUBLIC, NOW, 24)
    with pytest.raises(ValueError):
        report.verify(envelope, 'other', PUBLIC, NOW, 24)
    with pytest.raises(ValueError):
        report.verify(envelope, 'acme', PUBLIC, NOW + dt.timedelta(days=3), 24)


def test_extra_fields_are_rejected():
    with pytest.raises(ValueError):
        report.validate(dict(sample(), nodeNames=['a']))


def test_verified_report_drives_badges():
    customer = {'id': 'acme', 'name': 'Acme', 'deployments': {},
                'reporting': {'nativeStaleAfterHours': 336, 'statusUrl': 'https://status.example/s.json', 'publicKey': PUBLIC}}
    value = sample()
    assert badges.native(customer, NOW.date(), value)['message'] == 'native reconcile applied'
    assert badges.usage(customer, value) == badges.endpoint('Acme usage', 'suite+' + value['version'][6:] + ' · k8s 1.33 k3s · 4-10 nodes', 'blue')
    assert badges.usage(customer, None)['message'] == 'not reporting'
    assert badges.native(customer, NOW.date(), sample([STATE, None]))['message'] == 'incomplete'


def test_any_number_of_customers_render(tmp_path):
    registry = json.loads((ROOT / 'customers/customers.json').read_text())
    extra = {'id': 'acme', 'name': 'Acme', 'deployments': {}, 'reporting': {'nativeStaleAfterHours': 336}}
    registry['customers'].append(extra)
    badges.render(tmp_path, registry, NOW.date(), reports={})
    assert (tmp_path / 'acme-native.json').exists() and (tmp_path / 'acme-usage.json').exists()
    assert '| Acme |' in badges.table(registry, 'en')


def test_livehook_grant_is_read_only_and_exact():
    for path in (ROOT / 'customers/livehook/deploy').glob('*.yaml'):
        for doc in yaml.safe_load_all(path.read_text()):
            for rule in doc.get('rules', []):
                assert set(rule['verbs']) <= {'get', 'list'}
                assert 'secrets' not in rule.get('resources', [])
                if rule.get('resources') == ['configmaps']:
                    assert rule['verbs'] == ['get'] and rule['resourceNames'][0].startswith('ssa-state-')
