"""Package the product catalog and consume the reviewed customer installation projection."""
import json
from pathlib import Path
import yaml

base = Path(__file__).resolve().parent
cluster = base.parents[2] / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "catalog-migration.yaml").read_text())
name = "billing-eighti-install-v1"
for obj in (cm, job):
    obj["metadata"]["name"] = name
pod = job["spec"]["template"]["spec"]
pod["volumes"][0]["configMap"]["name"] = name
for key in ("organization", "installation", "accountUID", "issuer"):
    pod["containers"][0]["env"].append({"name": "INSTALL_" + key.upper(),
        "valueFrom": {"configMapKeyRef": {"name": "billing-eighti-install-input-v1", "key": key}}})
tools = json.loads((base / "tools.json").read_text())
assert [tool["name"] for tool in tools] == ["definition.update", "agent.register", "access.grant", "access.revoke"]
assert all(t["name"] == t["upstreamName"] for t in tools)
# Go marshals struct properties in declaration order, schema maps in sorted key order.
raw = json.dumps(tools, separators=(",", ":"), ensure_ascii=False)
assert "$tools$" not in raw and not set("<>&") & set(raw)
cm["data"]["migration.sql"] = (base / "migration.sql").read_text().replace("@TOOLS@",raw)
(cluster / "eighti-install.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
