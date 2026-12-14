import copy
import datetime as dt
import importlib.util
import json
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('deployment_badges', ROOT / 'operations/customers/deployment_badges.py')
badges = importlib.util.module_from_spec(spec)
spec.loader.exec_module(badges)
REGISTRY = json.loads((ROOT / 'customers/customers.json').read_text())
TODAY = dt.date(2026, 12, 14)


def test_readme_and_site_tables_match_registry():
    for lang, path in badges.READMES.items():
        text = path.read_text()
        assert badges.replace(text, badges.table(REGISTRY, lang)) == text, path.name
    for lang, path in badges.PAGES.items():
        text = path.read_text()
        assert badges.replace(text, badges.site_table(REGISTRY, lang)) == text, path.name


def test_native_and_usage_endpoints(tmp_path):
    badges.render(tmp_path, REGISTRY, TODAY)
    native = json.loads((tmp_path / 're8ch-native.json').read_text())
    usage = json.loads((tmp_path / 're8ch-usage.json').read_text())
    assert (native['label'], native['message'], native['color']) == ('RE8CH', 'native reconcile applied', 'brightgreen')
    assert (usage['label'], usage['message'], usage['color']) == ('RE8CH usage', 'reporting off', 'lightgrey')
    index = json.loads((tmp_path / 'index.json').read_text())
    assert len(index['receipts']) == len(list(badges.receipts(REGISTRY)))


def test_old_receipts_turn_stale(tmp_path):
    badges.render(tmp_path, REGISTRY, TODAY + dt.timedelta(days=30))
    assert json.loads((tmp_path / 're8ch-native.json').read_text())['message'] == 'stale'


def test_opted_in_customer_without_report_is_not_success():
    customer = dict(REGISTRY['customers'][0], usage={'environment': 'x'})
    assert badges.usage(customer)['message'] == 'not reporting'


@pytest.mark.parametrize('field,value', [
    ('run', 'https://github.com/other/repo/actions/runs/1'),
    ('sourceRevision', 'abc'),
    ('date', 'yesterday'),
])
def test_receipt_must_be_scoped(field, value):
    registry = copy.deepcopy(REGISTRY)
    registry['customers'][0]['deployments']['identity']['receipts'][0][field] = value
    with pytest.raises(ValueError):
        list(badges.receipts(registry))


def test_reporting_grant_is_read_only_and_exact():
    docs = [d for f in ('customers/access/base/reader.yaml', 'customers/access/overlays/re8ch/state-reader.yaml')
            for d in yaml.safe_load_all((ROOT / f).read_text())]
    for doc in docs:
        for rule in doc.get('rules', []):
            assert set(rule['verbs']) <= {'get', 'list'}
            if rule.get('resources') == ['configmaps']:
                assert rule['verbs'] == ['get'] and rule['resourceNames'][0].startswith('ssa-state-')
            assert 'secrets' not in rule.get('resources', [])
