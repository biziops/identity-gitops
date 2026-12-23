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

RELEASE = "identity-access-domain-supabase-pg-re8ch"
CONTRACT = ROOT / "contracts" / (RELEASE + ".yaml")
SOURCE = ROOT / "releases" / RELEASE / "resources.yaml"


@pytest.mark.parametrize("case", ["success", "failed", "wrong payload", "sql", "image", "sidecar", "other", "unscoped"])
def test_preflight_only(tmp_path, monkeypatch, case):
    for key in ("ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "EXECUTOR_AUDIENCE"):
        monkeypatch.delenv(key, raising=False)
    for key, value in dict(GITHUB_REPOSITORY="biziops/identity-gitops", GITHUB_REF="refs/heads/main",
                           GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123").items():
        monkeypatch.setenv(key, value)
    contract = yaml.safe_load(CONTRACT.read_text())
    objects = list(yaml.safe_load_all(SOURCE.read_text()))
    added = [d for d in objects if object_identity(d) in ssa.PREFLIGHT]
    objects = [d for d in objects if d not in added]
    before = json.loads(json.dumps(contract))
    before["spec"]["authorization"]["objectNames"].remove("billing-siren-preflight-v1")
    inventory = sorted(object_identity(d) for d in objects)
    before["spec"]["inventory"]["digest"] = digest(ssa.canonical(inventory))
    path = tmp_path / "contract.yaml"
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
                if executor.siren_preflight_only and case == "failed":
                    return subprocess.CompletedProcess(args, 1, "", "denied")
        elif args[:2] != ["kubectl", "get"]:
            pytest.fail(f"unexpected command {args[:2]}")
        return subprocess.CompletedProcess(args, 0, "original-uid 45", "")

    executor = ssa.Executor(runner=runner)
    executor.apply_only = True

    def reconcile(contract):
        path.write_text(yaml.safe_dump(contract))
        archive, manifest = compile_bundle(contract, yaml.safe_dump_all(objects).encode())
        bundle.write_bytes(archive)
        metadata.write_text(json.dumps({**manifest, "payloadDigest": digest(archive)}))
        operation_materialize.request(path, metadata, tmp_path, reference, digest(archive), request)
        return executor.reconcile(contract, json.loads(request.read_text()), bundle, tmp_path, verify_signature=False)

    assert reconcile(before)["outcome"] == "applied"
    old = bundle.read_bytes()
    writes.clear()
    dry.clear()
    executor.siren_preflight_only = case != "unscoped"
    objects.extend(added)
    job, cm = sorted(added, key=object_identity)
    pod = job["spec"]["template"]["spec"]
    if case == "sql":
        cm["data"]["preflight.sql"] += "select 1;"
    if case == "image":
        pod["containers"][0]["image"] = "postgres@sha256:" + "a" * 64
    if case == "sidecar":
        pod["containers"].append(pod["containers"][0].copy())
    if case == "other":
        objects[0]["metadata"]["labels"] = {"changed": "true"}
    if case not in ("success", "failed"):
        with pytest.raises(ssa.Rejected):
            reconcile(contract)
        assert not writes and not dry
        return
    result = reconcile(contract)
    assert dry == list(ssa.PREFLIGHT)
    assert writes == list(ssa.PREFLIGHT)[:1 if case == "failed" else 2]
    assert result["outcome"] == ("failed" if case == "failed" else "applied")
    state = ssa.Store(tmp_path, RELEASE).state()
    assert state["appliedDigest"] == digest(old if case == "failed" else bundle.read_bytes())
