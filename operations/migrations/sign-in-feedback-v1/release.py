"""Render the sign-in feedback migration, or its removal with --rollback, for the existing Identity owner."""
import argparse
from pathlib import Path
import yaml

parser = argparse.ArgumentParser()
parser.add_argument("--rollback", action="store_true")
rollback = parser.parse_args().rollback
root = Path(__file__).resolve().parents[3]
cluster = root / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "gitops-cli-native-oauth.yaml").read_text())
name = "supabase-sign-in-feedback-" + ("rollback-v1" if rollback else "v1")
for obj in (cm, job):
    obj["metadata"]["name"] = name
# A Job that expires is created and run again by the next release.
del job["spec"]["ttlSecondsAfterFinished"]
spec = job["spec"]["template"]["spec"]
del spec["initContainers"]
assert len(spec["containers"]) == 1 and spec["containers"][0]["name"] == "identity-owner"
spec["volumes"][0]["configMap"]["name"] = name
source = Path(__file__).with_name("rollback.sql") if rollback else root / "sql/139_identity_sign_in_feedback.sql"
sql = source.read_text()
assert sql.endswith("commit;\n")
cm["data"] = {"admin-owner.sql": sql}
(cluster / "identity-sign-in-feedback.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
