"""Publish the reviewed SQL and CronJob without replaying or accepting the entire domain."""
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


def select(contract, objects):
    spec = contract["spec"]
    if (contract["metadata"]["name"] != RELEASE
            or spec["target"] != {"cluster": "re8ch", "namespace": "supabase-pg-re8ch"}
            or spec["provenance"]["environment"] != "release-executor-identity-access"
            or spec["authorization"]["forceConflictObjects"] or spec["lifecycle"]["prune"]):
        raise ValueError("unexpected supplier contract")
    index = {object_identity(o): o for o in objects}
    if len(index) != len(objects) or any(
            key not in index or digest(canonical(index[key])) != value for key, value in PINS.items()):
        raise ValueError("expected exact renewal pair")
    return [index[key] for key in PINS]


def publish(contract, operation, bundle, root):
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
        selected = executor.with_audit(select(contract, objects), operation)
        manager = contract["spec"]["authorization"]["fieldManager"]
        for dry in (True, False):
            executor.apply(selected, manager, dry_run=dry)
        return {"releaseId": RELEASE, "digest": operation["bundle"]["digest"],
                "appliedInventory": list(PINS), "domainAccepted": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for arg in ("contract", "operation", "bundle", "root"):
        parser.add_argument("--" + arg, type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(publish(yaml.safe_load(args.contract.read_text()),
                             json.loads(args.operation.read_text()), args.bundle, args.root)))
