import json
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "operations/releases"))
import operation_materialize
import ssa_executor as ssa
from unified_bundle import compile_bundle, digest, object_identity

RELEASE = "identity-access-domain-payments"
CONTRACT = ROOT / "contracts" / (RELEASE + ".yaml")
SOURCE = ROOT / "releases" / RELEASE / "resources.yaml"


@pytest.mark.parametrize("case", ["success", "billing change", "other service", "enabled", "failed", "wrong payload"])
def test_payment_registry_rollout(tmp_path, monkeypatch, case):
    for key in ("ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "EXECUTOR_AUDIENCE"):
        monkeypatch.delenv(key, raising=False)
    for key, value in dict(GITHUB_REPOSITORY="biziops/identity-gitops", GITHUB_REF="refs/heads/main",
                           GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123").items():
        monkeypatch.setenv(key, value)
    contract = yaml.safe_load(CONTRACT.read_text())
    objects = list(yaml.safe_load_all(SOURCE.read_text()))
    registry = next(obj for obj in objects if object_identity(obj) == ssa.REGISTRY)
    container = registry["spec"]["template"]["spec"]["containers"][0]
    bindings = container["env"][-15:]
    assert [item["value"] for item in bindings[:3]] == ["disabled"] * 3
    del container["env"][-15:]
    container["image"] = "ghcr.io/biziops/pg-billing@sha256:" + "a" * 64
    bundle = tmp_path / "release.bundle"
    metadata = tmp_path / "metadata.json"
    request = tmp_path / "operation.json"
    reference = ssa.artifact_reference("biziops/identity-gitops", RELEASE)
    writes, dry = [], []

    def runner(args, **kwargs):
        if args[:3] == ["flux", "pull", "artifact"]:
            (Path(args[-1]) / "release.bundle").write_bytes(old if case != "wrong payload" else b"wrong")
        elif args[:2] == ["kubectl", "apply"]:
            assert "--force-conflicts" not in args
            target = object_identity(json.loads(kwargs["input"]))
            if "--dry-run=server" in args:
                dry.append(target)
            else:
                writes.append(target)
                if executor.payment_registry_only and case == "failed":
                    return subprocess.CompletedProcess(args, 1, "", "denied")
        elif args[:2] != ["kubectl", "get"]:
            pytest.fail(f"unexpected command {args[:2]}")
        return subprocess.CompletedProcess(args, 0, "original-uid 45", "")

    executor = ssa.Executor(runner=runner)
    executor.apply_only = True

    def reconcile():
        archive, manifest = compile_bundle(contract, yaml.safe_dump_all(objects).encode())
        bundle.write_bytes(archive)
        metadata.write_text(json.dumps({**manifest, "payloadDigest": digest(archive)}))
        operation_materialize.request(CONTRACT, metadata, tmp_path, reference, digest(archive), request)
        return executor.reconcile(contract, json.loads(request.read_text()), bundle, tmp_path, verify_signature=False)

    assert reconcile()["outcome"] == "applied"
    old = bundle.read_bytes()
    writes.clear()
    dry.clear()
    executor.payment_registry_only = True
    container["env"].extend(bindings)
    container["image"] = "ghcr.io/biziops/pg-billing@sha256:" + "b" * 64
    if case == "billing change":
        registry["spec"]["replicas"] += 1
    if case == "other service":
        objects[0]["spec"]["replicas"] += 1
    if case == "enabled":
        bindings[1]["value"] = "enabled"
    if case not in {"success", "failed"}:
        with pytest.raises(ssa.Rejected):
            reconcile()
        assert writes == []
        return
    result = reconcile()
    assert len(set(dry)) == len(objects)
    assert writes == [ssa.REGISTRY]
    assert result["outcome"] == ("failed" if case == "failed" else "applied")
    state = ssa.Store(tmp_path, RELEASE).state()
    assert state["appliedDigest"] == digest(old if case == "failed" else bundle.read_bytes())
    assert len(state["inventory"]) == len(objects)


def test_payment_registry_scope_bypasses_retirement():
    workflow = (ROOT / ".github/workflows/static-release.yml").read_text()
    block = workflow.split("scope=()", 1)[1].split("operation_materialize.py hydrate", 1)[0]
    narrow, standard = block.split("else")
    assert "inputs.payment_registry_only" in narrow and "--payment-registry-only" in narrow
    assert "retire_legacy_runtime" not in narrow and "retire_legacy_runtime" in standard
    assert 'ssa_executor.py --apply-only "${scope[@]}"' in workflow
