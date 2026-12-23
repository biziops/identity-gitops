import importlib.util
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('siren_release', ROOT / 'operations/migrations/siren-commerce-v1/release.py')
release = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release)


def test_bundles_are_disjoint_and_locked():
    billing = release.render('billing', 're8ch_billing')
    payment = release.render('payment', 're8ch_billing', 'fixture_rw', 'fixture_ro')
    for number in range(122, 134):
        marker = f'sql/{number}_'
        assert (marker in billing) == (number in (124, 126, 128, 133))
        assert (marker in payment) != (marker in billing)


def test_changed_sql_fails_closed(monkeypatch, tmp_path):
    monkeypatch.setattr(release, 'ROOT', tmp_path)
    (tmp_path / 'sql').mkdir()
    (tmp_path / 'sql/122_payment_software_checkout.sql').write_text('begin; commit;')
    with pytest.raises(ValueError, match='Unreviewed source'):
        release.render('billing', 're8ch_billing')


@pytest.mark.parametrize('args', [
    ('billing', 'postgres'),
    ('payment', 're8ch_billing'),
    ('payment', 're8ch_billing', 'shared', 'shared'),
    ('payment', 're8ch_billing', "role'", 'other'),
    ('billing', 're8ch_billing', 'fixture_rw', 'fixture_ro'),
])
def test_rejects_unapproved_inputs(args):
    with pytest.raises(ValueError):
        release.render(*args)
