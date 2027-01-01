#!/usr/bin/env python3
"""Run server-side dry-run with force conflicts limited to contract identities."""

import argparse
import os
import subprocess
from pathlib import Path

import yaml

try:
    from .unified_bundle import object_identity
except ImportError:
    from unified_bundle import object_identity


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--contract", type=Path, required=True)
    parser.add_argument("--rendered", type=Path, required=True)
    args = parser.parse_args()

    contract = yaml.safe_load(args.contract.read_text())
    authorization = contract["spec"]["authorization"]
    manager = authorization["fieldManager"]
    allowed_force = set(authorization.get("forceConflictObjects", []))

    objects = [doc for doc in yaml.safe_load_all(args.rendered.read_text()) if doc]
    if os.environ.get("BILLING_STRATEGY_ONLY") == "true":
        import json
        from billing_strategy import Executor, run
        print(json.dumps(run(Executor(), contract, objects, takeover=os.environ.get("BILLING_TRANSFER") == "true")))
        return
    hive = os.environ.get("HIVE_ONLY") == "true"
    if hive or os.environ.get("PEER_RENEWAL_ONLY") == "true":
        from peer_renewal import select
        objects = select(contract, objects, hive)
    for item in objects:
        identity = object_identity(item)
        command = [
            "kubectl", "apply", "--server-side", "--dry-run=server",
            "--validate=false", f"--field-manager={manager}", "-f", "-", "-o", "name",
        ]
        if identity in allowed_force:
            command.insert(3, "--force-conflicts")
        subprocess.run(command, input=yaml.safe_dump(item, sort_keys=False), text=True, check=True)


if __name__ == "__main__":
    main()
