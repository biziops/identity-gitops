import copy
import importlib.util
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('deployment_badges', ROOT / 'operations/customers/deployment_badges.py')
badges = importlib.util.module_from_spec(spec)
spec.loader.exec_module(badges)
REGISTRY = json.loads((ROOT / 'customers/customers.json').read_text())


def test_readme_tables_match_registry():
    for lang, path in badges.READMES.items():
        text = path.read_text()
        assert badges.replace(text, badges.table(REGISTRY, lang)) == text, path.name
    for lang, (path, prefix) in badges.PAGES.items():
        text = path.read_text()
        assert badges.replace(text, badges.site_table(REGISTRY, lang, prefix)) == text, path.name


def test_one_badge_per_receipt(tmp_path):
    written = badges.render(tmp_path, REGISTRY)
    services = [r['service'] for _, _, r in badges.receipts(REGISTRY)]
    assert len(written) == 2 * len(services) + 1
    index = json.loads((tmp_path / 'index.json').read_text())
    assert [r['service'] for r in index['receipts']] == services
    for service in services:
        value = json.loads((tmp_path / f're8ch-{service}-deployment.json').read_text())
        assert value['label'] == service and value['message'].startswith('2026-')


def test_unpublished_runtime_is_never_healthy():
    receipt = {'service': 'x', 'date': '2026-12-12', 'runtimeObservation': {'status': 'healthy snapshot'}}
    assert badges.health(receipt) == 'unpublished'
    assert badges.badge(receipt)['color'] == 'lightgrey'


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
