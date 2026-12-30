"""Publish the reviewed supplier pair without replaying or accepting the entire domain."""
import argparse
import json
from pathlib import Path

import yaml

from unified_bundle import canonical, digest, object_identity

RELEASE = "identity-access-domain-supabase-pg-re8ch"
PINS = {
    "core/ConfigMap/supabase-pg-re8ch/billing-eighti-mesh-v1":
        "sha256:e452ebe215044f03d0b90dc1233568d975105c457395269cff684c236abcabdf",
    "batch/CronJob/supabase-pg-re8ch/billing-eighti-mesh-v1":
        "sha256:40afecc37521bb6e1731017091d60db00c1c734c8921cb608df310f87c799df3",
}


HIVE_PINS = {
    "core/ConfigMap/supabase-pg-re8ch/billing-eighti-hive-v2": "sha256:0c88911f564757e4e9f0419959ed4fb9425e5aa9d534529854f6b51463d189fb",
    "batch/Job/supabase-pg-re8ch/billing-eighti-hive-v2": "sha256:4aa51bf0251cf86c8b18681380144b271412200c250248a270e353e436d9c503"
}


def select(contract, objects, hive=False):
    pins = HIVE_PINS if hive else PINS
    spec = contract["spec"]
    if (contract["metadata"]["name"] != RELEASE
            or spec["target"] != {"cluster": "re8ch", "namespace": "supabase-pg-re8ch"}
            or spec["provenance"]["environment"] != "release-executor-identity-access"
            or spec["authorization"]["forceConflictObjects"] or spec["lifecycle"]["prune"]):
        raise ValueError("unexpected supplier contract")
    index = {object_identity(o): o for o in objects}
    if len(index) != len(objects) or any(
            key not in index or digest(canonical(index[key])) != value for key, value in pins.items()):
        raise ValueError("expected exact supplier pair")
    return [index[key] for key in pins]


def publish(contract, operation, bundle, root, hive=False):
    from ssa_executor import Executor, Store
    executor = Executor()
    executor.apply_only = True
    store = Store(root, RELEASE)
    with store.lock():
        manifest, objects, _ = executor.validate(contract, operation, bundle, store)
        if (operation["releaseId"] != RELEASE or operation["action"] != "reconcile"
                or operation.get("forceConflictObjects")
                or manifest["inventoryDigest"] != contract["spec"]["inventory"]["digest"]):
            raise ValueError("expected signed supplier inventory")
        executor.verify_signature(operation)
        selected = executor.with_audit(select(contract, objects, hive), operation)
        manager = contract["spec"]["authorization"]["fieldManager"]
        for dry in (True, False):
            executor.apply(selected, manager, dry_run=dry)
        return {"releaseId": RELEASE, "digest": operation["bundle"]["digest"],
                "appliedInventory": list(HIVE_PINS if hive else PINS), "domainAccepted": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for arg in ("contract", "operation", "bundle", "root"):
        parser.add_argument("--" + arg, type=Path, required=True)
    parser.add_argument("--hive", action="store_true")
    args = parser.parse_args()
    print(json.dumps(publish(yaml.safe_load(args.contract.read_text()),
                             json.loads(args.operation.read_text()), args.bundle, args.root, args.hive)))
