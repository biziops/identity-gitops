import subprocess
from pathlib import Path

import yaml

from operations.releases import bounded_dry_run


def test_force_conflicts_is_limited_to_contract_allowlist(tmp_path, monkeypatch):
    contract = tmp_path / "contract.yaml"
    rendered = tmp_path / "rendered.yaml"
    contract.write_text(yaml.safe_dump({
        "spec": {"authorization": {
            "fieldManager": "re8ch-release/test",
            "forceConflictObjects": ["core/ConfigMap/demo/allowed"],
        }}
    }))
    rendered.write_text("""---
apiVersion: v1
kind: ConfigMap
metadata: {name: allowed, namespace: demo}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: denied, namespace: demo}
""")
    calls = []
    monkeypatch.setattr(subprocess, "run", lambda command, **kwargs: calls.append(command))
    monkeypatch.setattr("sys.argv", ["bounded_dry_run.py", "--contract", str(contract), "--rendered", str(rendered)])

    bounded_dry_run.main()

    assert "--force-conflicts" in calls[0]
    assert "--force-conflicts" not in calls[1]
