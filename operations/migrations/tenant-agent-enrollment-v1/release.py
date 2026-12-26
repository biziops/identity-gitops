"""Reuse only the existing Identity owner, avoiding OAuth changes."""
from pathlib import Path
import yaml

root = Path(__file__).resolve().parents[3]
cluster = root / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "gitops-cli-native-oauth.yaml").read_text())
name = "supabase-tenant-agent-enrollment-v1"
for obj in (cm, job):
    obj["metadata"]["name"] = name
spec = job["spec"]["template"]["spec"]
del spec["initContainers"]
assert len(spec["containers"]) == 1 and spec["containers"][0]["name"] == "identity-owner"
spec["volumes"][0]["configMap"]["name"] = name
sql = (root / "sql/114_identity_agent_enrollment.sql").read_text()
assert sql.endswith("commit;\n")
cm["data"] = {"admin-owner.sql": sql}
(cluster / "tenant-agent-enrollment.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
