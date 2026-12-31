#!/usr/bin/env python3
"""Validate the bounded identity-access release profile."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[2]
CONTRACT_ROOT = ROOT / "contracts"
REPOSITORY = "biziops/identity-gitops"
LEGACY_REPOSITORY = "re8ch/identity-gitops"
WORKFLOW = ".github/workflows/static-release.yml"
ENVIRONMENT = "release-executor-identity-access"
AUDIENCE = "https://kube-api.re8ch.com/release-executor-identity-access"
GROUP = "re8ch:release-executor:identity-access"
SIGNER = f"https://github.com/{REPOSITORY}/{WORKFLOW}@refs/heads/main"
REPLAY_WORKFLOW = ".github/workflows/identity-access-reconcile.yml"
REPLAY_ENVIRONMENT = "release-reconciler-identity-access"
REPLAY_AUDIENCE = "https://kube-api.re8ch.com/release-reconciler-identity-access"

ACTIVE_RELEASES = frozenset({
    "identity-access-domain-observability-ai",
    "identity-access-domain-auth",
    "identity-access-domain-supabase-identity",
    "identity-access-domain-supabase-billing",
    "identity-access-domain-payments",
})


INPUTS = "identity-access-workload-inputs"
PUBLISHABLE_RELEASES = ACTIVE_RELEASES | {INPUTS, "identity-access-domain-supabase-pg-re8ch"}


def sha256(path: Path) -> str:
    return "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()


def validate_contract(path: Path) -> dict[str, str]:
    resolved = path.resolve()
    if CONTRACT_ROOT.resolve() not in resolved.parents or resolved.suffix not in {".yaml", ".yml"}:
        raise ValueError("contract must be a YAML file under contracts")
    if resolved.stem not in PUBLISHABLE_RELEASES:
        raise ValueError("legacy mixed-domain contract is frozen outside supplier publication")
    contract = yaml.safe_load(resolved.read_text())
    spec = contract["spec"]
    if contract["metadata"]["name"] not in PUBLISHABLE_RELEASES:
        raise ValueError("legacy mixed-domain contract is frozen outside supplier publication")
    if INPUTS in (resolved.stem, contract["metadata"]["name"]):
        if (resolved != CONTRACT_ROOT / (INPUTS + ".yaml") or contract["metadata"]["name"] != INPUTS
                or spec["target"]["namespace"] != "auth" or spec["source"]["path"] != "releases/" + INPUTS
                or spec["authorization"] != {
                    "fieldManager": "re8ch-release/" + INPUTS, "resources": ["core/ConfigMap"],
                    "objectNames": ["workload-input-grants"], "allowClusterScoped": False,
                    "requireExisting": True, "forceConflictObjects": []}
                or spec["lifecycle"]["prune"] is not False):
            raise ValueError("input grants require the dedicated existing-only ConfigMap contract")
    billing = "identity-access-domain-supabase-pg-re8ch"
    if billing in (resolved.stem, contract["metadata"]["name"]) or spec["target"].get("namespace") == "supabase-pg-re8ch":
        auth = spec.get("authorization", {})
        preflight = resolved == CONTRACT_ROOT / "siren-preflight" / (billing + ".yaml")
        expected_source = "releases/siren-preflight" if preflight else "releases/" + billing
        if not (
            resolved.stem == contract["metadata"]["name"] == billing
            and spec["target"].get("namespace") == "supabase-pg-re8ch"
            and spec["source"].get("path") == expected_source
            and auth.get("objectNames") == ["billing-catalog-approval-v1", "billing-catalog-collaboration-v1", "billing-catalog-direct-v1", "billing-catalog-eighti-meta-v1", "billing-catalog-installed-v1", "billing-catalog-invocation-v1", "billing-catalog-native-mcp-v1", "billing-catalog-openapi-grant-v1", "billing-catalog-provider-v1", "billing-catalog-publication-v1", "billing-eighti-confirm-v1", "billing-eighti-health-v1", "billing-eighti-hive-v2", "billing-eighti-inbox-v1", "billing-eighti-install-v2", "billing-eighti-mailcheck-v1", "billing-eighti-maildiag-v1", "billing-eighti-mesh-v1", "billing-eighti-meta-v1", "billing-eighti-peer-v1", "billing-eighti-read-v1", "billing-eighti-renew-v1", "billing-eighti-resolver-v1", "billing-eighti-resolver-v2", "billing-eighti-services-v1", "billing-eighti-subscription-v1"] + (["billing-siren-preflight-v1"] if preflight else [])
            and sorted(auth.get("resources", [])) == ["batch/CronJob", "batch/Job", "core/ConfigMap"]
            and auth.get("allowClusterScoped") is False
            and auth.get("forceConflictObjects") == []
            and spec.get("lifecycle", {}).get("prune") is False
        ):
            raise ValueError("mixed-domain publication is frozen outside the billing migration")
    if spec["target"].get("cluster") != "re8ch":
        raise ValueError("identity profile requires the exact RE8CH cluster")
    if spec.get("authorityDomain") != "identity-access":
        raise ValueError("contract authorityDomain must be identity-access")
    if not contract["metadata"]["name"].startswith("identity-access-"):
        raise ValueError("contract name is outside identity-access")
    expected = {
        "repository": REPOSITORY,
        "workflow": WORKFLOW,
        "ref": "refs/heads/main",
        "environment": ENVIRONMENT,
        "audience": AUDIENCE,
        "signer": SIGNER,
    }
    for field, value in expected.items():
        if spec["provenance"].get(field) != value:
            raise ValueError(f"contract provenance {field} must be {value}")
    source = spec["source"]
    source_path = source.get("path", "")
    if source.get("repository") != REPOSITORY or not source_path.startswith("releases/"):
        raise ValueError("contract source must resolve inside this repository")
    if source.get("renderer") != "kustomize" or source.get("revision") != "github-main-reviewed":
        raise ValueError("identity canary must use the reviewed static Kustomize source")
    return {
        "release-id": contract["metadata"]["name"],
        "namespace": spec["target"]["namespace"],
        "domain": "identity-access",
        "environment": ENVIRONMENT,
        "audience": AUDIENCE,
        "kubernetes-group": GROUP,
        "signer": SIGNER,
    }


def replay_provenance(contract: dict) -> dict[str, str] | None:
    spec = contract["spec"]
    source_repository = spec["provenance"].get("repository")
    if source_repository not in {REPOSITORY, LEGACY_REPOSITORY}:
        return None
    expected = {"repository": source_repository, "workflow": WORKFLOW, "ref": "refs/heads/main",
                "environment": ENVIRONMENT, "audience": AUDIENCE,
                "signer": f"https://github.com/{source_repository}/{WORKFLOW}@refs/heads/main"}
    if spec.get("authorityDomain") != "identity-access" or any(spec.get("provenance", {}).get(k) != v for k, v in expected.items()):
        return None
    return {"repository": REPOSITORY, "workflow": REPLAY_WORKFLOW, "ref": "refs/heads/main",
            "environment": REPLAY_ENVIRONMENT, "audience": REPLAY_AUDIENCE}


def replay_matrix() -> list[dict[str, str]]:
    result = []
    for path in sorted(CONTRACT_ROOT.glob("identity-access-*.yaml")):
        if path.stem not in ACTIVE_RELEASES:
            continue
        profile = validate_contract(path.relative_to(ROOT))
        result.append({**profile, "contract": str(path.relative_to(ROOT)),
                       "environment": REPLAY_ENVIRONMENT, "audience": REPLAY_AUDIENCE})
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--contract", type=Path)
    parser.add_argument("--replay-matrix", action="store_true")
    parser.add_argument("--github-output", type=Path)
    args = parser.parse_args()
    if args.replay_matrix:
        print(json.dumps({"include": replay_matrix()}, separators=(",", ":")))
        return 0
    if args.contract is None:
        parser.error("--contract is required unless --replay-matrix is used")
    result = validate_contract(args.contract)
    if args.github_output:
        with args.github_output.open("a") as output:
            for key, value in result.items():
                output.write(f"{key}={value}\n")
    else:
        print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
