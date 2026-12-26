"""Package the reviewed SQL as one atomic production billing migration."""
from pathlib import Path
import re
import yaml

root = Path(__file__).resolve().parents[3]
base = root / "operations/migrations"
cm, job = yaml.safe_load_all((base / "catalog-audience-v3/resources.yaml").read_text())
name = "billing-catalog-openapi-v2"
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
do $$begin
 if current_database()<>'re8ch_billing' or pg_is_in_recovery() then raise exception 'wrong target'; end if;
 if (select relowner from pg_class where oid='bifurcate.mcp_servers'::regclass) <> 're8ch_catalog_owner'::regrole then raise exception 'unexpected catalog owner'; end if;
 if pg_has_role('re8ch_catalog_owner','SET') or
    has_schema_privilege('re8ch_catalog_owner','commerce_api','CREATE') or
    has_schema_privilege('re8ch_catalog_owner','bifurcate','CREATE') or
    has_schema_privilege('re8ch_catalog_owner','bifurcate_api','CREATE') or
    has_table_privilege('re8ch_catalog_owner','bifurcate.tool_bindings','TRIGGER')
 then raise exception 'unexpected pre-existing grant'; end if;
end$$;
grant create on schema bifurcate,bifurcate_api,commerce_api to re8ch_catalog_owner;
grant usage on schema commerce_api to re8ch_catalog_owner;
grant select on bifurcate.ready_tool_bindings to re8ch_catalog_owner;
grant select (revision_ref,definition,definition_sha256) on bifurcate.tool_revisions to re8ch_catalog_owner;
grant trigger on bifurcate.tool_bindings to re8ch_catalog_owner;
grant re8ch_catalog_owner to current_user with set true;
set local role re8ch_catalog_owner;"""]
for module in ("catalog-public-v1","catalog-openapi-v1"):
    source = (base / module / "migration.sql").read_text()
    body = source.split("set local role re8ch_billing_migrator;")[1].rsplit("commit;",1)[0]
    if re.search(r"(?im)^(commit|rollback|begin);",body):
        raise ValueError(module)
    sql.append(body)
sql.append("""reset role;
grant re8ch_catalog_owner to current_user with set false;
revoke create on schema bifurcate,bifurcate_api,commerce_api from re8ch_catalog_owner;
revoke trigger on bifurcate.tool_bindings from re8ch_catalog_owner;
grant execute on function bifurcate_api.active_openapi_operations(text) to mcp_catalog_runtime;
select has_function_privilege('mcp_catalog_runtime','bifurcate_api.active_openapi_operations(text)','EXECUTE');
select count(*) from bifurcate_api.active_openapi_operations('re8ch');
reset role;
notify pgrst,'reload schema';
commit;""")
cm["immutable"] = True
cm["data"]["migration.sql"] = "\n".join(sql)
(root / "clusters/re8ch/catalog-migration.yaml").write_text(yaml.safe_dump_all([cm, job], sort_keys=False))
