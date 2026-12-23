"""The workload input rollout must never reconcile other identity resources."""
import copy
import json
from pathlib import Path
import subprocess
import sys

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "operations/releases"))
import operation_materialize
import ssa_executor as ssa
from unified_bundle import compile_bundle, digest, object_identity

RELEASE = "identity-access-domain-auth"
CONTRACT = ROOT / "contracts" / (RELEASE + ".yaml")
SOURCE = ROOT / "releases" / RELEASE / "resources.yaml"


@pytest.mark.parametrize("case", ["success", "unrelated", "route", "image", "baseline", "failed", "mixed"])
def test_scoped_input_gateway(tmp_path, monkeypatch, case):
    for key in ("ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "EXECUTOR_AUDIENCE"):
        monkeypatch.delenv(key, raising=False)
    for key, value in dict(GITHUB_REPOSITORY="biziops/identity-gitops", GITHUB_REF="refs/heads/main",
                           GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123").items():
        monkeypatch.setenv(key, value)
    contract = yaml.safe_load(CONTRACT.read_text())
    reference = ssa.artifact_reference("biziops/identity-gitops", RELEASE)
    bundle, metadata, request = [tmp_path / name for name in ("release.bundle", "metadata.json", "operation.json")]
    desired = list(yaml.safe_load_all(SOURCE.read_bytes()))
    before = copy.deepcopy(desired)
    gateway, *routes = ssa.INPUT_GATEWAY_TARGETS
    for obj in before:
        identity = object_identity(obj)
        if identity == gateway:
            spec = obj["spec"]["template"]["spec"]
            container = spec["containers"][0]
            assert container["env"].pop()["name"] == "WORKLOAD_INPUT_GRANTS_FILE"
            assert spec["volumes"][0]["projected"]["sources"].pop()["configMap"]["name"] == "workload-input-grants"
            container["image"] = "ghcr.io/biziops/pg-identity@sha256:8a645a9fd21d1e8c2f106b3802440e27066df62583e6e786c0e0f9db9d6e3384"
        elif identity in routes:
            match = obj["spec"]["rules"][0]["matches"].pop(1)
            assert match == {"method": "POST", "path": {"type": "Exact", "value": "/auth/v1/workload-input-decision"}}
    if case == "baseline":
        before[0]["spec"]["replicas"] += 1
    if case == "unrelated":
        desired[0]["spec"]["replicas"] += 1
    if case == "route":
        next(o for o in desired if object_identity(o) == routes[0])["spec"]["rules"][0]["matches"].pop(1)
    if case == "image":
        next(o for o in desired if object_identity(o) == gateway)["spec"]["template"]["spec"]["containers"][0]["image"] = "other@sha256:" + "0" * 64

    writes, dry = [], []

    def runner(args, **kwargs):
        if args[:2] == ["kubectl", "apply"]:
            assert "--force-conflicts" not in args
            target = object_identity(json.loads(kwargs["input"]))
            if "--dry-run=server" in args:
                dry.append(target)
            else:
                writes.append(target)
                if executor.workload_input_gateway_only and case == "failed":
                    return subprocess.CompletedProcess(args, 1, "", "denied")
        elif args[:2] != ["kubectl", "get"]:
            pytest.fail(f"unexpected command {args[:2]}")
        return subprocess.CompletedProcess(args, 0, "original-uid 45", "")

    executor = ssa.Executor(runner=runner)
    executor.apply_only = True

    def reconcile(objects):
        archive, manifest = compile_bundle(contract, yaml.safe_dump_all(objects).encode())
        bundle.write_bytes(archive)
        metadata.write_text(json.dumps({**manifest, "payloadDigest": digest(archive)}))
        operation_materialize.request(CONTRACT, metadata, tmp_path, reference, digest(archive), request)
        return executor.reconcile(contract, json.loads(request.read_text()), bundle, tmp_path, verify_signature=False)

    assert reconcile(before)["outcome"] == "applied"
    prior = bundle.read_bytes()
    writes.clear()
    dry.clear()
    executor.workload_input_gateway_only = True
    executor.payment_registry_only = case == "mixed"
    if case not in {"success", "failed"}:
        with pytest.raises(ssa.Rejected):
            reconcile(desired)
        assert writes == dry == []
        return
    result = reconcile(desired)
    assert dry == list(ssa.INPUT_GATEWAY_TARGETS)
    assert writes == ([gateway] if case == "failed" else dry)
    assert result["outcome"] == ("failed" if case == "failed" else "applied")
    state = ssa.Store(tmp_path, RELEASE).state()
    assert state["appliedDigest"] == digest(prior if case == "failed" else bundle.read_bytes())
    assert len(state["inventory"]) == len(desired)
