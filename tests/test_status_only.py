import json
from pathlib import Path
from types import SimpleNamespace

import pytest
import yaml

from test_ssa_release_executor import executor
from receipt_reconcile import Observer, observe
from profile import ACTIVE_RELEASES

ROOT = Path(__file__).resolve().parents[1]


def test_dispatch_is_per_service_and_read_only():
    workflows = ROOT / '.github/workflows'
    scheduler = yaml.safe_load((workflows / 'service-reconcile-schedule.yml').read_text())
    dispatch = scheduler['jobs']['dispatch']
    assert set(dispatch['strategy']['matrix']['release']) == ACTIVE_RELEASES
    assert len(dispatch['steps']) == 1
    assert dispatch['steps'][0]['run'].startswith('gh workflow run identity-access-reconcile.yml ')
    text = (workflows / 'identity-access-reconcile.yml').read_text()
    for mutation in ('apply-only', 'shared_writer', 'ssa_executor.py', 'state-patch', 'retire_legacy_runtime',
                     'kubectl patch', 'kubectl apply', 'kubectl delete', 'kubectl create', 'static-release.yml'):
        assert mutation not in text
    assert 'cosign verify' in text
    steps = yaml.safe_load(text)['jobs']['reconcile']['steps']
    check = next(s for s in steps if 'receipt_reconcile.py' in s.get('run', ''))
    assert not check.get('continue-on-error')


@pytest.mark.parametrize("verb", ["patch", "delete", "create", "replace", "apply", "edit"])
def test_observer_never_executes_writes(verb):
    reader = Observer(runner=lambda *args, **kwargs: pytest.fail("executed a write"))
    with pytest.raises(ValueError, match="only permits GET"):
        reader.command(["kubectl", verb, "--dry-run=server"])


@pytest.mark.parametrize("case,expected", [
    ("ok", "healthy"), ("unready", "degraded"), ("changed", "superseded"),
    ("image", "drift"), ("ownership", "drift"), ("deleting", "drift")])
def test_observe(case, expected):
    item = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "api", "namespace": "demo"},
            "spec": {"template": {"spec": {"containers": [{"name": "api", "image": "example:1"}]}}}}
    live = json.loads(json.dumps(item))
    live["metadata"]["annotations"] = {"delivery.re8ch.com/release-id": "foreign" if case == "ownership" else "demo"}
    live["status"] = {"availableReplicas": 0 if case == "unready" else 1}
    if case == "image":
        live["spec"]["template"]["spec"]["containers"][0]["image"] = "example:2"
    if case == "deleting":
        live["metadata"]["deletionTimestamp"] = "pending"
    contract = {"metadata": {"name": "demo"}, "spec": {"lifecycle": {}}}
    snapshot = {"metadata": {"name": "accepted", "namespace": "demo"}, "data": {"accepted-state.json": "1"}}

    def run(argv, **kwargs):
        assert argv[:2] == ["kubectl", "get"]
        result = live
        if argv[2] == "configmap":
            result = {"data": {"accepted-state.json": "2"}} if case == "changed" else snapshot
        return SimpleNamespace(returncode=0, stdout=json.dumps(result))

    assert observe(Observer(runner=run), [item], contract, snapshot) == expected
