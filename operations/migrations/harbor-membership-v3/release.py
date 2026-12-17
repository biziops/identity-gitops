"""Reuse only the existing Identity owner, avoiding OAuth changes."""
from pathlib import Path
import yaml

root = Path(__file__).resolve().parents[3]
cluster = root / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "gitops-cli-native-oauth.yaml").read_text())
name = "supabase-harbor-membership-v3"
for obj in (cm, job):
    obj["metadata"]["name"] = name
spec = job["spec"]["template"]["spec"]
del spec["initContainers"]
assert len(spec["containers"]) == 1 and spec["containers"][0]["name"] == "identity-owner"
spec["volumes"][0]["configMap"]["name"] = name
sql = (root / "sql/106_identity_harbor_manager_session.sql").read_text()
assert sql.endswith("commit;\n")
cm["data"] = {"admin-owner.sql": sql}
(cluster / "harbor-manager-session.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
