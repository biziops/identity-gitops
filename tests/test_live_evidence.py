import importlib
from pathlib import Path
import pytest

@pytest.fixture
def runner(monkeypatch):
    root = Path(__file__).resolve().parents[1]
    monkeypatch.syspath_prepend(str(root/'operations/live'))
    monkeypatch.syspath_prepend(str(root/'operations/billing-acceptance'))
    return importlib.import_module('runner')


@pytest.mark.parametrize('service', ['identity','billing','bifurcate'])
def test_policy_rejection_forces_prior_chain_without_reusing_failed_receipt(monkeypatch,runner,service):
    events = []
    old = {'receipt':'prior','limit_ms':300000}
    monkeypatch.setattr(runner,'load',lambda s: dict(accepted=old,outcome='accepted'))
    monkeypatch.setattr(runner,'save',lambda s,d: events.append((s,d)))
    def execute(s,limit,receipt,force,attempt):
        assert s == service
        if limit == 1:
            assert receipt=='prior'
            raise RuntimeError('over budget')
        assert limit==300000 and force and receipt is None
        return dict(old,receipt='verified')
    monkeypatch.setattr(runner,'execute',execute)
    with pytest.raises(RuntimeError,match='over budget'):
        runner.promote(service,1,False)
    assert [d['outcome'] for _,d in events]==['pending','rejected','restored']
    assert events[-1][1]['accepted']['receipt']=='verified'


def test_recovery_failure_cannot_be_accepted(monkeypatch,runner):
    events=[]
    monkeypatch.setattr(runner,'save',lambda s,d: events.append(d))
    def fail(*args):
        raise ValueError('still unavailable')
    monkeypatch.setattr(runner,'execute',fail)
    with pytest.raises(ValueError):
        runner.restore('identity',{'limit_ms':5000},{})
    assert events[-1]['outcome']=='recovery_failed'
