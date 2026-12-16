"""Reuse the reviewed Billing Job with only the migration and object name changed."""
from pathlib import Path
import yaml

base = Path(__file__).resolve().parent
cluster = base.parents[2] / "clusters/re8ch"
cm, job = yaml.safe_load_all((cluster / "catalog-migration.yaml").read_text())
name = "billing-catalog-provider-v1"
for obj in (cm, job):
    obj["metadata"]["name"] = name
job["spec"]["template"]["spec"]["volumes"][0]["configMap"]["name"] = name
cm["data"]["migration.sql"] = (base / "migration.sql").read_text()
(cluster / "catalog-provider.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
