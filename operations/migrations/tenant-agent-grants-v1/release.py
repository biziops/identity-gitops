"""Reuse only the existing Identity owner, avoiding OAuth changes."""
from pathlib import Path
import yaml

root = Path(__file__).resolve().parents[3]
cluster = root / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "gitops-cli-native-oauth.yaml").read_text())
name = "supabase-tenant-agent-grants-v1"
for obj in (cm, job):
    obj["metadata"]["name"] = name
spec = job["spec"]["template"]["spec"]
del spec["initContainers"]
assert len(spec["containers"]) == 1 and spec["containers"][0]["name"] == "identity-owner"
spec["volumes"][0]["configMap"]["name"] = name
sql = (root / "sql/101_identity_agent_authority.sql").read_text()
assert sql.endswith("commit;\n")
cm["data"] = {"admin-owner.sql": sql.removesuffix("commit;\n") + "notify pgrst, 'reload schema';\ncommit;\n"}
(cluster / "tenant-agent-grants.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
