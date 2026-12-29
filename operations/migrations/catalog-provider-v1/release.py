"""Reuse the reviewed Billing Job with only the migration and object name changed."""
from pathlib import Path
import yaml

base = Path(__file__).resolve().parent
cluster = base.parents[2] / "clusters/re8ch"
for module in ('catalog-provider', 'catalog-approval', 'catalog-collaboration', 'catalog-eighti-meta', 'catalog-installed', 'catalog-invocation', 'catalog-native-mcp', 'catalog-publication'):
    cm, job = yaml.safe_load_all((cluster / "catalog-migration.yaml").read_text())
    name = f"billing-{module}-v1"
    for obj in (cm, job):
        obj["metadata"]["name"] = name
    job["spec"]["template"]["spec"]["volumes"][0]["configMap"]["name"] = name
    cm["data"]["migration.sql"] = (base.parent / f"{module}-v1" / "migration.sql").read_text()
    (cluster / f"{module}.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
