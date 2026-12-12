from types import SimpleNamespace
from uuid import uuid4

import pytest

from operations.live import ledger


def test_no_customer_units_or_unverified_actors(monkeypatch):
    calls = []
    monkeypatch.setattr(ledger, '_query', lambda *a, **kw: calls.append((a, kw)))
    a, b = str(uuid4()), str(uuid4())
    with pytest.raises(RuntimeError, match='denomination'):
        ledger.close_book(ledger.BILLING, {'unit': 'CREDITS'})
    with pytest.raises(RuntimeError, match='subjects'):
        ledger.open_book(ledger.BILLING, a, a)
    with pytest.raises(ValueError):
        ledger.open_book(ledger.BILLING, a, "fake';select 1")
    assert not calls
    with pytest.raises(RuntimeError, match='ordinary assurance actors'):
        ledger.open_book(ledger.BILLING, a, b)
    assert len(calls) == 1 and calls[0][0][0] == ledger.IDENTITY
    assert 'example[.]invalid' in calls[0][0][1] and not calls[0][1].get('write')


def test_operator_rejects_other_databases_and_live_identity_writes():
    for db in ('other',ledger.IDENTITY):
        with pytest.raises(RuntimeError, match='untrusted database'):
            ledger._query(db, 'select 1;', write=True)


def test_compensation_is_visible_and_uses_recorded_counterparties(monkeypatch):
    pending = dict(unit='HOTCHECK',consumer=str(uuid4()),provider=str(uuid4()))
    commands = []
    responses = iter((True,True,[pending],dict(zero=True,balanced=True,compensated=True)))
    def query(db,sql,**kw):
        assert db == ledger.BILLING
        commands.append(sql)
        return next(responses)
    monkeypatch.setattr(ledger, '_query', query)
    assert ledger.recover_books(ledger.BILLING)[0]['compensated']
    close = commands[-1]
    assert all(key in close for key in (pending['consumer'],pending['provider']))
    assert all(step in close for step in ('measurement_settle','measurement_refund',
        'quota_close','quota_reconcile','credit_reconcile','gnc_transfer_valid'))
    assert 'delete from' not in close.lower()


def test_funding_and_retirement_use_fixed_commodity_and_native_adjustments():
    schema = ledger._script('bootstrap')
    assert "('HOTCHECK',0,false)" in schema
    assert schema.count('not valid') == 3
    assert 'single_open_run' in schema
    for name, marker in (('open',':fund'), ('close',':retire')):
        code = ledger._script(name)
        assert "billing.gnc_post('adjustment'" in code and marker in code
        assert '10000' in code and "'HOTCHECK'" in code
        assert 'insert into gnucash.' not in code


def test_redaction_and_transaction_defaults(monkeypatch):
    def process(cmd,**options):
        assert '-XAtq' in cmd and 'ON_ERROR_STOP=1' in cmd
        assert 'begin isolation level serializable' in options['input']
        assert "lock_timeout='3s'" in options['input']
        return SimpleNamespace(returncode=3,stderr='ERROR:  23505: hidden identifier')
    monkeypatch.setattr(ledger.subprocess,'run',process)
    with pytest.raises(RuntimeError, match='23505') as exc:
        ledger._query(ledger.BILLING, 'select 1;', write=True)
    assert 'hidden' not in str(exc.value)
