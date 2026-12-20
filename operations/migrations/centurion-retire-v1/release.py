"""Run revocation with the established GoTrue and Identity database owners."""
from pathlib import Path

import yaml

root = Path(__file__).resolve().parents[3]
cluster = root / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "gitops-cli-native-oauth.yaml").read_text())
name = "supabase-centurion-retire-v1"
for obj in (cm, job):
    obj["metadata"]["name"] = name
spec = job["spec"]["template"]["spec"]
assert [c["name"] for c in spec["initContainers"]] == ["auth-owner"]
assert [c["name"] for c in spec["containers"]] == ["identity-owner"]
spec["volumes"][0]["configMap"]["name"] = name
cm["data"] = {
    "auth-owner.sql": (root / "sql/115_centurion_auth_owner.sql").read_text(),
    "admin-owner.sql": (root / "sql/115_centurion_retire.sql").read_text(),
}
(cluster / "centurion-retire.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
