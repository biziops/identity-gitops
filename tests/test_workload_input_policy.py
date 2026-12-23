"""Only the reviewed, existing policy may be changed by this release."""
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

NAME = "identity-access-workload-inputs"
CONTRACT = ROOT / "contracts" / (NAME + ".yaml")
SOURCE = ROOT / "releases" / NAME


@pytest.mark.parametrize("case", ["success", "stale", "extra_key", "missing", "unauthorized"])
def test_only_reviewed_grants_apply(tmp_path, monkeypatch, case):
    for key in ("ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "EXECUTOR_AUDIENCE"):
        monkeypatch.delenv(key, raising=False)
    for key, value in dict(GITHUB_REPOSITORY="biziops/identity-gitops", GITHUB_REF="refs/heads/main",
                           GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123").items():
        monkeypatch.setenv(key, value)
    contract = yaml.safe_load(CONTRACT.read_text())
    assert contract["spec"]["authorization"]["requireExisting"] is True
    assert contract["spec"]["authorization"]["forceConflictObjects"] == []
    obj = yaml.safe_load(subprocess.check_output(["kubectl", "kustomize", str(SOURCE)]))
    assert obj["data"] == {"grants.json": (SOURCE / "grants.json").read_text()}
    if case == "stale":
        obj["data"]["grants.json"] += " "
    if case == "extra_key":
        obj["data"]["token"] = "forbidden"
    if case == "unauthorized":
        obj["metadata"]["namespace"] = "elsewhere"
        with pytest.raises(ValueError):
            compile_bundle(contract, yaml.safe_dump(obj).encode())
        return
    archive, manifest = compile_bundle(contract, yaml.safe_dump(obj).encode())
    bundle, metadata, request = [tmp_path / name for name in ("release.bundle", "metadata.json", "operation.json")]
    bundle.write_bytes(archive)
    metadata.write_text(json.dumps({**manifest, "payloadDigest": digest(archive)}))
    reference = ssa.artifact_reference("biziops/identity-gitops", NAME)
    operation_materialize.request(CONTRACT, metadata, tmp_path, reference, digest(archive), request)
    writes = []

    def runner(args, **kwargs):
        if args[:2] == ["kubectl", "apply"]:
            assert "--force-conflicts" not in args
            item = json.loads(kwargs["input"])
            assert object_identity(item) == "core/ConfigMap/auth/workload-input-grants"
            assert item["metadata"]["uid"] == "original-uid"
            assert item["metadata"]["annotations"] == {"delivery.re8ch.com/policy-release-id": NAME}
            writes.append("--dry-run=server" in args)
        else:
            assert args[:2] == ["kubectl", "get"]
        return subprocess.CompletedProcess(args, 0, "" if case == "missing" else "original-uid 45", "")

    executor = ssa.Executor(runner=runner)
    executor.apply_only = True
    if case != "success":
        with pytest.raises(ssa.Rejected):
            executor.reconcile(contract, json.loads(request.read_text()), bundle, tmp_path, verify_signature=False)
        assert not writes
        return
    result = executor.reconcile(contract, json.loads(request.read_text()), bundle, tmp_path, verify_signature=False)
    assert result["outcome"] == "applied" and writes == [True, False]
