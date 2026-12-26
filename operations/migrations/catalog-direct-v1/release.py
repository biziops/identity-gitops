"""Build the incremental migration from the immutable predecessor function bodies."""
from pathlib import Path
import hashlib
import yaml

HERE = Path(__file__).resolve().parent
CLUSTER = HERE.parents[2] / 'clusters/re8ch'
OLD = "'https://tools.service.re8ch.com/tenant-plugin/mcp'"
NEW = "'https://db-rw.re8ch.com/catalog/v1/mcp'"


def render():
    api = (HERE.parent / 'catalog-openapi-v1/migration.sql').read_text()
    supplier = (HERE.parent / 'catalog-provider-v1/migration.sql').read_text()
    guards = []
    updates = []
    for signature, script in [
        ('bifurcate_api.active_openapi_operations(text)', api),
        ('bifurcate_api.openapi_revision_ready(text,text)', api),
        ('bifurcate.prebind_openapi_service(text,text,text,text,text,text,text,text)', supplier),
    ]:
        prefix = 'create or replace function ' + signature.split('(')[0]
        original = prefix + script.split(prefix, 1)[1].split('$$;', 1)[0] + '$$;'
        if original.count(OLD) != 1:
            raise ValueError(signature)
        if script is supplier:
            # Preserve exact replays of old bindings without changing existing registrations.
            revised = original.replace(OLD, NEW).replace('definition=upstream and enabled',
                f"(definition=upstream or definition=jsonb_set(upstream,'{{endpoint}}',to_jsonb({OLD}::text))) and enabled")
            owner = 're8ch_billing_migrator'
        else:
            revised = original.replace('=' + OLD, f' in ({OLD}, {NEW})')
            owner = 're8ch_catalog_owner'
        def digest(statement):
            return hashlib.sha256(statement.split('$$')[1].encode()).hexdigest()
        guards.append(f"""if not exists (select from pg_proc where oid='{signature}'::regprocedure
    and proowner='{owner}'::regrole and encode(sha256(convert_to(prosrc,'UTF8')),'hex')
    in ('{digest(original)}','{digest(revised)}'))
 then raise exception 'unexpected function {signature}'; end if;""")
        updates.append(revised)
    return '\n'.join(["""begin isolation level serializable;
set local lock_timeout='5s';
set local statement_timeout='45s';
do $$begin
 if current_database()<>'re8ch_billing' or current_user<>'supabase_admin' or pg_is_in_recovery()
   or pg_has_role('re8ch_catalog_owner','SET')
   or has_schema_privilege('re8ch_catalog_owner','bifurcate_api','CREATE')
 then raise exception 'wrong target or unexpected catalog privileges'; end if;""",
        *guards, """end$$;
grant create on schema bifurcate_api to re8ch_catalog_owner;
grant re8ch_catalog_owner to current_user with set true;
set local role re8ch_catalog_owner;""", *updates[:2], """reset role;
grant re8ch_catalog_owner to current_user with set false;
revoke create on schema bifurcate_api from re8ch_catalog_owner;
set local role re8ch_billing_migrator;""", updates[2], """reset role;
do $$begin
 if not has_function_privilege('mcp_catalog_runtime','bifurcate_api.active_openapi_operations(text)','EXECUTE')
 or has_function_privilege('billing_commerce_runtime','bifurcate.prebind_openapi_service(text,text,text,text,text,text,text,text)','EXECUTE')
 then raise exception 'unexpected runtime grants'; end if;
end$$;
select audience, count(*) from bifurcate_api.active_openapi_operations('re8ch') group by audience;
commit;"""])


if __name__ == '__main__':
    cm, job = yaml.safe_load_all((CLUSTER / 'catalog-migration.yaml').read_text())
    name = 'billing-catalog-direct-v1'
    cm['metadata']['name'] = job['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (CLUSTER / 'catalog-direct.yaml').write_text(yaml.safe_dump_all([cm,job], sort_keys=False))
