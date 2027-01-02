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


@pytest.mark.parametrize("case", [
    "success", "billing change", "other service", "enabled", "failed", "wrong payload",
    "old image drift", "wrong image", "prior env drift", "other secret", "missing binding", "image only",
])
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
    container["env"], _ = ssa.siren_profile.resolve(container["env"])
    bindings = container["env"][-8:]
    assert [item["value"] for item in bindings[:3]] == ["disabled"] * 3
    desired_image = ssa.DB_REGISTRY_IMAGE
    if case != "image only":
        container["env"][-5:-5] = [
            {"name": "SOFTWARE_STRIPE_ACCOUNT", "value": "acct_1RiefVIKuwqUGLEp"},
            {"name": "SOFTWARE_PAYPAL_SIREN_PRODUCT", "value": "PROD-6XB645962B158553X"},
            {"name": "SOFTWARE_PAYPAL_SIREN_PLAN", "value": "P-13532321JF201520ENMVQ4GQ"},
        ]
        for key in ("PAYPAL_APP_ID", "PAYPAL_MERCHANT", "PAYPAL_WEBHOOK_ID", "USAGE_PAYPAL_WEBHOOK_ID"):
            ref = {"name": "siren-paypal-live", "key": key, "optional": True}
            container["env"].append({"name": "SOFTWARE_" + key, "valueFrom": {"secretKeyRef": ref}})
        container["image"] = ssa.LEGACY_REGISTRY_IMAGE
        if case == "old image drift":
            container["image"] = "ghcr.io/biziops/pg-billing@sha256:" + "a" * 64
        if case == "prior env drift":
            container["env"][-1]["valueFrom"]["secretKeyRef"]["optional"] = False
    bundle = tmp_path / "release.bundle"
    metadata = tmp_path / "metadata.json"
    request = tmp_path / "operation.json"
    reference = ssa.artifact_reference("biziops/identity-gitops", RELEASE)
    writes, dry = [], []

    def runner(args, **kwargs):
        if args[:3] == ["gitops", "artifact", "pull"]:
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
    if case != "image only":
        container["env"][-15:] = bindings
        container["image"] = desired_image
    if case in {"wrong image", "image only"}:
        container["image"] = "ghcr.io/biziops/pg-billing@sha256:" + "b" * 64
    if case == "other secret":
        bindings[-1]["valueFrom"]["secretKeyRef"]["name"] = "other"
    if case == "missing binding":
        container["env"].pop()
    if case == "billing change":
        registry["spec"]["replicas"] += 1
    if case == "other service":
        objects[0]["spec"]["replicas"] += 1
    if case == "enabled":
        bindings[1]["value"] = "enabled"
    if case not in {"success", "failed", "image only"}:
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


@pytest.mark.parametrize("profile", ssa.siren_profile.PROFILES)
def test_siren_no_unreviewed_settings(profile):
    import copy

    objects = list(yaml.safe_load_all(SOURCE.read_text()))
    target = next(obj for obj in objects if object_identity(obj) == ssa.REGISTRY)
    container = target["spec"]["template"]["spec"]["containers"][0]
    baseline, _ = ssa.siren_profile.resolve(container["env"])
    container["image"] = ssa.WALLET_REGISTRY_IMAGE
    container["env"] = ssa.siren_profile.settings(baseline, "checkout")
    current = copy.deepcopy(objects)
    container["env"] = ssa.siren_profile.settings(baseline, profile)
    assert ssa.siren_profile.resolve(container["env"]) == (baseline, profile)
    if profile != "disabled":
        assert all(not row["valueFrom"]["secretKeyRef"]["optional"]
                   for row in container["env"] if row["name"].startswith("SOFTWARE_") and "valueFrom" in row)
    ssa.verify_registry_diff(current, objects)
    if profile.endswith("mandates"):
        disabled = copy.deepcopy(objects)
        prev = next(obj for obj in disabled if object_identity(obj) == ssa.REGISTRY)
        prev["spec"]["template"]["spec"]["containers"][0]["env"] = baseline
        with pytest.raises(ssa.Rejected):
            ssa.verify_registry_diff(disabled, objects)
    rendered = ssa.siren_profile.render(SOURCE.read_text(), profile)
    assert ssa.siren_profile.render(rendered, profile) == rendered
    assert ssa.siren_profile.render(rendered, "disabled") == ssa.siren_profile.render(SOURCE.read_text(), "disabled")
    container["image"] = ssa.LEGACY_REGISTRY_IMAGE
    with pytest.raises(ssa.Rejected):
        ssa.verify_registry_diff(current, objects)
    container["image"] = ssa.WALLET_REGISTRY_IMAGE
    container["env"].append({"name": "SOFTWARE_SANDBOX_CHECKOUT", "value": "enabled"})
    with pytest.raises(ssa.Rejected):
        ssa.verify_registry_diff(current, objects)


def test_product_rollout_keeps_checkout_and_all_other_objects():
    import copy

    objects = list(yaml.safe_load_all(SOURCE.read_text()))
    target = next(obj for obj in objects if object_identity(obj) == ssa.REGISTRY)
    c = target["spec"]["template"]["spec"]["containers"][0]
    baseline, _ = ssa.siren_profile.resolve(c["env"])
    c["env"] = ssa.siren_profile.settings(baseline, "checkout")
    c["image"] = ssa.PREVIOUS_WALLET_IMAGE
    prior = copy.deepcopy(objects)
    c["image"] = ssa.WALLET_REGISTRY_IMAGE
    ssa.verify_registry_diff(prior, objects)
    ssa.verify_registry_diff(objects, prior)
    ssa.verify_registry_diff(objects, objects)
    c["image"] = ssa.DB_REGISTRY_IMAGE
    with pytest.raises(ssa.Rejected):
        ssa.verify_registry_diff(prior, objects)
    c["image"] = ssa.WALLET_REGISTRY_IMAGE
    c["env"] = ssa.siren_profile.settings(baseline, "stripe-mandates")
    with pytest.raises(ssa.Rejected):
        ssa.verify_registry_diff(prior, objects)


def test_discovery_image_requires_current_checkout_and_exact_environment():
    import copy

    objects = list(yaml.safe_load_all(SOURCE.read_text()))
    target = next(obj for obj in objects if object_identity(obj) == ssa.REGISTRY)
    container = target["spec"]["template"]["spec"]["containers"][0]
    assert container["image"] == ssa.DISCOVERY_IMAGE
    baseline, profile = ssa.siren_profile.resolve(container["env"])
    assert profile == "checkout"
    discovery = copy.deepcopy(objects)
    container["image"] = ssa.WALLET_REGISTRY_IMAGE
    ssa.verify_registry_diff(objects, discovery)
    ssa.verify_registry_diff(discovery, objects)
    ssa.verify_registry_diff(discovery, discovery)
    container["image"] = ssa.PREVIOUS_WALLET_IMAGE
    with pytest.raises(ssa.Rejected):
        ssa.verify_registry_diff(objects, discovery)
    container["image"] = ssa.WALLET_REGISTRY_IMAGE
    container["env"] = ssa.siren_profile.settings(baseline, "stripe-mandates")
    with pytest.raises(ssa.Rejected):
        ssa.verify_registry_diff(objects, discovery)
