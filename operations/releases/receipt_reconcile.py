"""Observe a signed accepted release without repair, dry-run apply or state writes."""
import json
import os
from pathlib import Path

import yaml
from ssa_executor import Executor, Store, object_identity


class Observer(Executor):
    def command(self, argv, stdin=None, timeout=60):
        if argv[:2] != ["kubectl", "get"]:
            raise ValueError("observation only permits GET")
        return super().command(argv, stdin, timeout)


def matches(item, live, release):
    if object_identity(live) != object_identity(item):
        return False
    if live["metadata"].get("annotations", {}).get("delivery.re8ch.com/release-id") != release:
        return False
    if live["metadata"].get("deletionTimestamp"):
        return False
    if item["kind"] in {"Deployment", "StatefulSet", "DaemonSet", "Job"}:
        desired = item["spec"]["template"]["spec"]
        observed = live["spec"]["template"]["spec"]
        for group in ("containers", "initContainers"):
            images = {c["name"]: c["image"] for c in observed.get(group, [])}
            if any(images.get(c["name"]) != c["image"] for c in desired.get(group, [])):
                return False
    return True


def observe(reader, objects, contract, snapshot):
    release = contract["metadata"]["name"]
    for item in objects:
        live = json.loads(reader.command(["kubectl", "get", "-f", "-", "-o", "json"], json.dumps(item)).stdout)
        if live.get("kind") == "List":
            live, = live["items"]
        if not matches(item, live, release):
            return "drift"
    healthy, _ = reader.wait_healthy(objects, 0, contract["spec"]["lifecycle"].get("healthChecks"))
    meta = snapshot["metadata"]
    current = json.loads(reader.command(["kubectl", "get", "configmap", meta["name"],
                                         "-n", meta["namespace"], "-o", "json"]).stdout)
    if current["data"]["accepted-state.json"] != snapshot["data"]["accepted-state.json"]:
        return "superseded"
    return "healthy" if healthy else "degraded"


def run(root, contract_path):
    contract = yaml.safe_load(contract_path.read_text())
    operation = json.loads((root / "operation.json").read_text())
    snapshot = json.loads((root / "state-cm.json").read_text())
    reader = Observer()
    store = Store(root / "executor-state", operation["releaseId"])
    _, objects, _ = reader.validate(contract, operation, root / "pulled/release.bundle", store)
    return observe(reader, objects, contract, snapshot)


if __name__ == "__main__":
    root = Path(os.environ["RUNNER_TEMP"])
    try:
        status = run(root, Path(os.environ["CONTRACT"]))
    except Exception:
        # API responses may include customer data. Never upload raw diagnostics.
        status = "unknown"
    report = {"releaseId": os.environ["RELEASE_ID"], "health": {"status": status}}
    (root / "observation.json").write_text(json.dumps(report) + "\n")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write(f'Observation: {report["releaseId"]} · {status}\n')
    raise SystemExit(0 if status == "healthy" else 1)
