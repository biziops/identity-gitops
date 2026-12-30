import copy
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "operations/releases"))
import peer_renewal as peer


@pytest.mark.parametrize("hive", [True, False])
def test_renewal_only(hive):
    contract = yaml.safe_load((ROOT / "contracts" / (peer.RELEASE + ".yaml")).read_text())
    objects = list(yaml.safe_load_all(subprocess.check_output(["kubectl", "kustomize", "releases/" + peer.RELEASE])))
    pair = peer.select(contract, objects, hive)
    assert [peer.object_identity(o) for o in pair] == list(peer.HIVE_PINS if hive else peer.PINS)
    assert len(objects) > len(pair) == 2
    for changed in (pair[:1], pair + pair, []):
        with pytest.raises(ValueError):
            peer.select(contract, changed, hive)
    for obj in copy.deepcopy(pair):
        altered = [obj if x["kind"] == obj["kind"] else x for x in pair]
        obj["metadata"]["labels"] = {"mutated": "true"}
        with pytest.raises(ValueError):
            peer.select(contract, altered, hive)
    contract["spec"]["target"]["cluster"] = "other"
    with pytest.raises(ValueError):
        peer.select(contract, pair, hive)


def test_scoped_publisher_checks_signature_and_preserves_domain(tmp_path, monkeypatch):
    import json
    import operation_materialize
    import ssa_executor
    from unified_bundle import compile_bundle, digest
    for key in ("ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "EXECUTOR_AUDIENCE"):
        monkeypatch.delenv(key, raising=False)
    for k, v in dict(GITHUB_REPOSITORY="biziops/identity-gitops", GITHUB_REF="refs/heads/main",
                     GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123").items():
        monkeypatch.setenv(k, v)
    path = ROOT / "contracts" / (peer.RELEASE + ".yaml")
    contract = yaml.safe_load(path.read_text())
    archive, manifest = compile_bundle(contract, subprocess.check_output(["kubectl","kustomize","releases/" + peer.RELEASE]))
    bundle, metadata, op = (tmp_path / v for v in ("release.bundle","manifest.json","op.json"))
    bundle.write_bytes(archive)
    metadata.write_text(json.dumps({**manifest, "payloadDigest": digest(archive)}))
    reference = ssa_executor.artifact_reference("biziops/identity-gitops", peer.RELEASE)
    operation_materialize.request(path, metadata, tmp_path, reference, digest(archive), op)
    calls = []

    def run(self, argv, stdin=None, **kwargs):
        if argv[:2] == ["cosign","verify"]:
            calls.append("signature")
        else:
            assert argv[:2] == ["kubectl","apply"] and "--force-conflicts" not in argv
            calls.append((peer.object_identity(json.loads(stdin)), "--dry-run=server" in argv))
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr(ssa_executor.Executor, "command", run)
    result = peer.publish(contract, json.loads(op.read_text()), bundle, tmp_path)
    assert not result["domainAccepted"]
    assert calls == ["signature"] + [(key, dry) for dry in (True,False) for key in peer.PINS]
    assert not (tmp_path / "state" / (peer.RELEASE+".json")).exists()
