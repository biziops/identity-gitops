"""Package the reviewed SQL as one atomic production billing migration."""
from pathlib import Path
import re
import yaml

root = Path(__file__).resolve().parents[3]
base = root / "operations/migrations"
cm, job = yaml.safe_load_all((base / "catalog-audience-v3/resources.yaml").read_text())
name = "billing-catalog-openapi-v1"
for obj in (cm, job):
    obj["metadata"]["name"] = name
pod = job["spec"]["template"]["spec"]
pod["volumes"][0]["configMap"]["name"] = name
job["spec"].pop("ttlSecondsAfterFinished", None)
job["spec"]["backoffLimit"] = 0
job["spec"]["activeDeadlineSeconds"] = 180
sql = ["""begin isolation level serializable;
set local lock_timeout='5s';
set local statement_timeout='90s';
set local role re8ch_billing_migrator;
do $$ begin
  if current_database() <> 're8ch_billing' or pg_is_in_recovery() then
    raise exception 'wrong billing target';
  end if;
end $$;
create temporary table before_catalog on commit drop as
select server_ref, revision_ref, tool_ref, owner_org_ref from bifurcate.active_mcp_catalog;
"""]
for module in ("catalog-audience-v3","catalog-notifications-v1","catalog-public-v1","catalog-openapi-v1"):
    source = (base / module / "migration.sql").read_text()
    body, count = re.subn(r"(?im)^begin(?: transaction isolation level serializable)?;\s*", "", source)
    if count != 1 or not body.rstrip().endswith("commit;"):
        raise ValueError(module)
    sql.append(body.rstrip()[:-7])
sql.append("""do $$ begin
  if exists (select * from pg_temp.before_catalog except
    select server_ref,revision_ref,tool_ref,owner_org_ref from bifurcate.active_mcp_catalog) then
    raise exception 'existing publication would disappear';
  end if;
  perform * from bifurcate_api.active_openapi_operations('re8ch');
  if not has_function_privilege('billing_commerce_runtime',
    'commerce_api.mcp_catalog_action(text,uuid,text,jsonb)','execute') then
    raise exception 'Commerce runtime access unavailable';
  end if;
end $$;
notify pgrst, 'reload schema';
commit;
""")
cm["immutable"] = True
cm["data"]["migration.sql"] = "\n".join(sql)
(root / "clusters/re8ch/catalog-migration.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
