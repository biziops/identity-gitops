from contextlib import nullcontext
from datetime import datetime
import importlib
from io import BytesIO
import json
from pathlib import Path
from types import SimpleNamespace
from uuid import uuid4

import pytest


@pytest.fixture
def pilot(monkeypatch, tmp_path):
    for directory in ('subscription', 'billing-acceptance', 'live'):
        monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[1]/'operations'/directory))
    sub = importlib.import_module('subscriber')
    hot = importlib.import_module('hot')
    scope = dict(domain='identity-access', component='identity-preferences', revision='a'*40,
                 environment='production', scenario='identity.preferences', run=str(uuid4()),
                 receipt_id='sha256:'+'b'*64)
    state = dict(outcome='accepted', accepted_head=scope['revision'], fingerprint='c'*64,
                 accepted={'choices': {'theme': ['dark', 'light']}})
    profile = tmp_path/'profile'
    profile.write_text('{}')
    config = dict(rpc='https://fixture.invalid/', profile=str(profile))
    pilot = SimpleNamespace(sub=sub, state=state, scope=scope, config=config, saved=[],
                            events=[], rows=b'0', cleanup=True,
                            permission={'enabled': True, 'expires': 2**40},
                            plan={'Run': ['preferences.theme'], 'Reuse': None})
    monkeypatch.setattr(sub.evidence, 'load', lambda _: state.copy())
    monkeypatch.setattr(sub, 'save', pilot.saved.append)
    monkeypatch.setattr(sub, 'grant', lambda: pilot.permission)
    monkeypatch.setattr(sub, 'fingerprint', lambda _: state['fingerprint'])
    monkeypatch.setattr(sub, 'context', lambda _: b'context')
    monkeypatch.setattr(hot, 'scope', lambda *_: 'scope')
    monkeypatch.setattr(hot, 'evidence_key', lambda: 'key')
    monkeypatch.setattr(hot, 'request', lambda *_: (200, state['accepted']['choices']))

    def sql(config, body):
        assert 'select count(*) from biziops_prefs.entries' in body
        pilot.events.append('query')
        return pilot.rows

    def cleanup():
        pilot.events.append('cleanup')
        return dict(account_deleted=pilot.cleanup)

    def spawn(*args, **kwargs):
        output = json.dumps(pilot.plan) + '\n"private-receipt"\n'
        pilot.child = SimpleNamespace(stdin=BytesIO(), stdout=BytesIO(output.encode()), wait=lambda timeout: 0)
        return nullcontext(pilot.child)

    monkeypatch.setattr(sub, 'sql', sql)
    monkeypatch.setattr(hot, 'Identity', lambda _: SimpleNamespace(
        user=str(uuid4()), token='private-token', anon='anon', start=lambda: None, cleanup=cleanup))
    monkeypatch.setattr(hot.subprocess, 'Popen', spawn)
    return pilot


def test_scoped_run(pilot, capsys):
    observations = pilot.sub.scoped_hot(pilot.config, pilot.scope)
    assert capsys.readouterr().out == ''
    assert pilot.events == ['query', 'cleanup', 'cleanup']
    request, ack = map(json.loads, pilot.child.stdin.getvalue().splitlines())
    assert request['Force'] and ack == {'Cleaned': True}
    evidence = pilot.saved[0]['evidence']
    assert evidence['receipt'] == 'private-receipt'
    assert datetime.fromisoformat(evidence['observed_at']).utcoffset().total_seconds() == 0
    assert observations == [
        dict(kind=k, scope=pilot.scope, at=evidence['observed_at'], passed=True)
        for k in ('consumer', 'cleanup')]


@pytest.mark.parametrize('fault', ['pending', 'wrong_head', 'extra', 'expired', 'disabled',
                                   'reused', 'leftover', 'account', 'drift', 'save'])
def test_no_report_on_failure(pilot, fault, monkeypatch):
    if fault == 'pending':
        pilot.state['pending'] = {}
    elif fault == 'wrong_head':
        pilot.scope['revision'] = 'b'*40
    elif fault == 'extra':
        pilot.scope['token'] = 'private'
    elif fault == 'expired':
        pilot.permission['expires'] = 1
    elif fault == 'disabled':
        pilot.permission['enabled'] = False
    elif fault == 'reused':
        pilot.plan.update(Run=[], Reuse=['preferences.theme'])
    elif fault == 'leftover':
        pilot.rows = b'1'
    elif fault == 'account':
        pilot.cleanup = False
    elif fault == 'drift':
        values = iter([pilot.state['fingerprint'], 'changed'])
        monkeypatch.setattr(pilot.sub, 'fingerprint', lambda _: next(values))
    elif fault == 'save':
        def fail(_):
            raise RuntimeError('save failed')
        monkeypatch.setattr(pilot.sub, 'save', fail)
    with pytest.raises(RuntimeError):
        pilot.sub.scoped_hot(pilot.config, pilot.scope)
    assert not pilot.saved


def test_legacy_status(pilot):
    pilot.state['evidence'] = {'receipt': 'private'}
    assert pilot.sub.status(pilot.config) == dict(
        accepted_head='a'*40, outcome='accepted', pending=False,
        fingerprint='c'*64, current_fingerprint='c'*64, accepted_at=None)
