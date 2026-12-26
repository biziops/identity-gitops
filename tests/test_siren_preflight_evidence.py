import importlib.util
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1] / 'installations/siren-commerce-v1'
SPEC = importlib.util.spec_from_file_location('siren_preflight', ROOT / 'verify.py')
verify = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verify)


def fixture():
    return [
        dict(database='re8ch_billing', create_role=True, read_billing_accounts=True,
             read_payment_registry=False, schema_create=dict(billing=True, payment=True, payment_api=True,
                                                            bifurcate_metering=True)),
        dict(payment_role_candidates=[
            dict(rolname=name, reader=True, writer=write, payment_api=write, connected=False, event_writer=None)
            for name, write in [('rw', True), ('ro', False)]]),
        dict(migration_markers={str(n): False for n in range(122, 132) if n != 130}),
        dict(paypal_130=False),
    ]


def rows(items):
    return '\n'.join(json.dumps(item, indent=2) for item in items)


def test_exact_reviewed_bytes(tmp_path):
    verify.check_files()
    for file in verify.PINS:
        (tmp_path / file).write_bytes((ROOT / file).read_bytes())
    for file in verify.PINS:
        (tmp_path / file).write_bytes(b'changed')
        with pytest.raises(ValueError):
            verify.check_files(tmp_path)
        (tmp_path / file).write_bytes((ROOT / file).read_bytes())


def test_initial_shared_database_only():
    text = rows(fixture())
    verify.compare(text, 'rw', 'ro')
    for rw, ro in [('ro', 'rw'), ('rw', 'rw'), ('missing', 'ro')]:
        with pytest.raises(ValueError):
            verify.compare(text, rw, ro)
    for malformed in (text + '{}', text.replace('"database":', '"database":"wrong","database":'), ''):
        with pytest.raises(ValueError):
            verify.compare(malformed, 'rw', 'ro')


@pytest.mark.parametrize('change', [
    lambda data: data[0].update(database='postgres'),
    lambda data: data[0].update(create_role=False),
    lambda data: data[0]['schema_create'].pop('payment'),
    lambda data: data[1]['payment_role_candidates'][1].update(writer=True),
    lambda data: data[1]['payment_role_candidates'][0].update(event_writer=True),
    lambda data: data[1]['payment_role_candidates'].append(data[1]['payment_role_candidates'][0]),
    lambda data: data[2]['migration_markers'].update({'124': True}),
    lambda data: data[2]['migration_markers'].pop('131'),
    lambda data: data[3].update(paypal_130=True),
])
def test_rejects_unverified_first_install(change):
    data = fixture()
    change(data)
    with pytest.raises(ValueError):
        verify.compare(rows(data), 'rw', 'ro')
