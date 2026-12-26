-- No DML. Existing function ACLs and owners are preserved. Only the trusted
-- Catalog definer can call the new billing projection.
begin isolation level serializable;
set local lock_timeout='3s';
set local statement_timeout='30s';
set local search_path=pg_catalog,pg_temp;
select pg_advisory_xact_lock(732846103);
do $$begin
 if session_user<>'supabase_admin' or current_user<>session_user
    or current_database()<>'re8ch_billing' or pg_is_in_recovery()
    or pg_has_role('re8ch_catalog_owner','SET')
    or has_schema_privilege('re8ch_catalog_owner','bifurcate_api','CREATE')
    or to_regprocedure('bifurcate_api.eighti_re8ch_bindings()') is not null
 then raise exception 'unexpected projection authority or replay'; end if;
@guards@
end$$;
set local role re8ch_billing_migrator;
create function bifurcate_api.eighti_re8ch_bindings()
returns table (owner_binding text,consumer_binding text,revision text,tool text,route text,scope text,digest text)
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
@products@
), proof as (
 select e.*,p.created_by_subject,p.publication_ref,r.revision_ref,b.binding_ref,b.service_binding_ref,b.service_instance_ref,
   left(encode(sha256(convert_to('eighti-re8ch-install-v1:re8ch:'||e.service,'UTF8')),'hex'),32) id
@source@
   and a.approved_at is not null and a.revoked_at is null
), eligible as (
 select e.*,
@subscriptions@
 from proof e
), live as (
 select e.*,b.binding_ref customer_binding,count(*) over(partition by e.service) copies
 from eligible e
 join bifurcate.tool_installations i on i.installation_ref='toolins_'||e.id
   and i.publication_ref=e.publication_ref and i.revision_ref=e.revision_ref
 join bifurcate.tool_audiences a on a.publication_ref=e.publication_ref and a.audience_ref=i.audience_ref
 join bifurcate.tool_bindings b on b.installation_ref=i.installation_ref
 where e.subscription_valid and e.no_pending
   and a.target_org_ref='re8ch' and a.audience_kind='organization' and a.state='active'
   and a.approved_by_subject=e.created_by_subject and a.requested_by_subject=e.created_by_subject
   and i.installed_by_subject=e.created_by_subject
   and a.audience_ref='toolaud_'||left(encode(sha256(convert_to(jsonb_build_array(
     'supplier-audience-v1','8iops'::text,'re8ch'::text,e.created_by_subject,e.service,
     e.publication_ref,e.revision_ref,e.binding_ref)::text,'UTF8')),'hex'),32)
   and a.approved_by_subject is not null and a.approved_at is not null and a.revoked_at is null
   and i.installed_org_ref='re8ch' and i.state='installed' and i.installed_at is not null and i.removed_at is null
   and b.owner_org_ref='re8ch' and b.provider_kind='openapi' and b.binding_ref='toolbind_'||e.id
   and b.service_instance_ref=e.service_instance_ref and b.service_binding_ref=e.service_binding_ref
   and b.state='ready' and b.ready_at is not null and b.revoked_at is null
   and (select count(*) from bifurcate.tool_bindings bx where bx.installation_ref=i.installation_ref)=1
)
select binding_ref,customer_binding,revision_ref,tool,path,scope,digest from live where copies=1
$$;
revoke all on function bifurcate_api.eighti_re8ch_bindings() from public;
grant execute on function bifurcate_api.eighti_re8ch_bindings() to re8ch_catalog_owner;
reset role;
grant create on schema bifurcate_api to re8ch_catalog_owner;
grant re8ch_catalog_owner to current_user with set true;
set local role re8ch_catalog_owner;
@openapi_header@
 with requested as (
@native@
 ), supplier(binding_ref,revision_ref,owner_org_ref,tool_ref,audience,scopes,operation_id,method,path,description,input_schema,definition_sha256) as (
@owner@
 ), exposed as (
 select n.* from requested n
 where not (org='re8ch' and (n.owner_org_ref='8iops' or n.tool_ref like 'tool://8iops/%'
                           or n.binding_ref in (@bindings@)))
 union all
 select b.consumer_binding,o.revision_ref,o.owner_org_ref,o.tool_ref,o.audience,o.scopes,
        o.operation_id,o.method,o.path,o.description,o.input_schema,o.definition_sha256
 from supplier o join bifurcate_api.eighti_re8ch_bindings() b on b.owner_binding=o.binding_ref
 where org='re8ch' and o.owner_org_ref='8iops' and o.revision_ref=b.revision and o.tool_ref=b.tool
   and o.method='get' and o.path=b.route and o.scopes=jsonb_build_array(b.scope)
   and o.audience='https://eighti.service.re8ch.com' and o.definition_sha256=b.digest
 )
 select e.* from exposed e where (select count(*) from exposed x where x.operation_id=e.operation_id)=1
 order by operation_id
$$;
@read_header@
@original_grants@
 union all
@consumer_grants@
$$;
reset role;
grant re8ch_catalog_owner to current_user with set false;
revoke create on schema bifurcate_api from re8ch_catalog_owner;
set local role re8ch_billing_migrator;
@resolver@
     and (not (b.binding_ref in (@bindings@) or (p_active_org_ref='re8ch'
              and (b.owner_org_ref='8iops' or b.tool_ref like 'tool://8iops/%')))
          or (p_active_org_ref='re8ch' and b.owner_org_ref='8iops' and b.binding_ref in (@bindings@)
              and (select count(*)=1 from bifurcate_api.active_openapi_operations('re8ch') o
                   where o.binding_ref=b.binding_ref and o.revision_ref=b.revision_ref
                     and o.owner_org_ref=b.owner_org_ref and o.tool_ref=b.tool_ref
                     and o.audience=b.provider_audience and o.scopes=b.allowed_scopes)))
$$;
reset role;
do $$begin
 if pg_has_role('re8ch_catalog_owner','SET') or has_schema_privilege('re8ch_catalog_owner','bifurcate_api','CREATE')
    or has_function_privilege('billing_commerce_runtime','bifurcate_api.eighti_re8ch_bindings()','EXECUTE')
    or has_function_privilege('eighti_runtime','bifurcate_api.eighti_re8ch_bindings()','EXECUTE')
    or has_function_privilege('mcp_catalog_runtime','bifurcate_api.eighti_re8ch_bindings()','EXECUTE')
 then raise exception 'unauthorized privilege change'; end if;
end$$;
commit;
