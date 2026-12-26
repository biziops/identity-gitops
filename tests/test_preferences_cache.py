import importlib
from pathlib import Path

import pytest


def test_only_the_key_local_catalog_can_vary(tmp_path, monkeypatch):
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[1]/'operations/subscription'))
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[1]/'operations/billing-acceptance'))
    hot = importlib.import_module('hot')
    monkeypatch.setattr(hot, 'ROOT', tmp_path)
    for name in ('hot.py', 'subscriber.py', 'release.py', 'native_fixture.py', 'grant.json',
                 'my_preferences.sql', 'Preferences.lean', 'signers', 'profile.json'):
        (tmp_path/name).write_bytes(b'local')
    def runtime(choices):
        return b"choices constant jsonb := '" + hot.canonical(choices) + b"';policy"
    def scope(choices):
        return hot.scope({}, choices, runtime(choices))
    old = dict(theme=['light','dark'], locale=['en','zh'])
    new = dict(old, theme=['contrast','dark'])
    assert scope(old) == scope(new)
    assert scope(old) != scope(dict(theme=old['theme']))
    assert scope(old) != hot.scope({}, old, runtime(old)+b' changed')
    with pytest.raises(RuntimeError):
        hot.scope({}, old, runtime(new))
    before = scope(old)
    (tmp_path/'grant.json').write_bytes(b'changed')
    assert before != scope(old)


def test_schema_drift_during_check_discards_receipt(monkeypatch):
    for directory in ('subscription', 'billing-acceptance', 'live'):
        monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[1]/'operations'/directory))
    subscriber = importlib.import_module('subscriber')
    observations = iter([b'api|owner|grant', b'api|owner|revoked'])

    def observe(config, query):
        assert 'repeatable read read only' in query
        assert 'nspname,nspowner,nspacl' in query
        assert "('api','biziops_prefs','auth')" in query
        return next(observations)

    monkeypatch.setattr(subscriber, 'sql', observe)
    monkeypatch.setattr(subscriber, 'check', lambda *args: {'receipt': 'candidate'})
    with pytest.raises(RuntimeError, match='runtime changed'):
        subscriber.verify({}, {'choices': {}}, {})
