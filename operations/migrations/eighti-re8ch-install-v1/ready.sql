-- Render only after validating restricted platform readbacks in ready.py.
@identity@
\connect re8ch_billing
begin isolation level serializable;
set local lock_timeout='3s';
set local statement_timeout='15s';
set local search_path=pg_catalog,pg_temp;
set local role re8ch_billing_migrator;
select pg_advisory_xact_lock(hashtextextended('eighti-re8ch-install-v1',0)) locked
\gset
do $$begin
 if current_database()<>'re8ch_billing' or session_user<>'supabase_admin' or pg_is_in_recovery()
    or current_user<>'re8ch_billing_migrator' or not pg_has_role('re8ch_billing_owner','USAGE')
    or to_timestamp(@observed@) not between clock_timestamp()-interval '5 minutes' and clock_timestamp()
    or exists(select from bifurcate_api.active_openapi_operations('re8ch') where owner_org_ref='8iops')
 then raise exception 'unexpected authority, stale rollout evidence or existing operation'; end if;
end$$;
@facts@,
targets as (
 select p.*,d.ref,d.manager,b.service_binding_ref,b.service_instance_ref,
  left(encode(sha256(convert_to('eighti-re8ch-install-v1:re8ch:'||p.service,'UTF8')),'hex'),32) id
 from proof p join decision d using(publication_ref)
 join bifurcate.ready_tool_bindings b using(publication_ref,revision_ref,binding_ref)
 where d.exact and (select count(*)=2 and bool_and(source_valid and subscription_valid and
      no_pending and audience_approved and not not_installed) from facts)
), installations as (
 update bifurcate.tool_installations i set state='installed',installed_at=statement_timestamp()
 from targets t where i.installation_ref='toolins_'||t.id and i.installed_org_ref='re8ch'
 and i.publication_ref=t.publication_ref and i.revision_ref=t.revision_ref and i.audience_ref=t.ref
 and i.installed_by_subject=t.manager and i.state='pending' and i.installed_at is null and i.removed_at is null
 returning i.installation_ref
), bindings as (
 update bifurcate.tool_bindings b set state='ready',ready_at=statement_timestamp(),updated_at=statement_timestamp()
 from targets t join installations i on i.installation_ref='toolins_'||t.id
 where b.binding_ref='toolbind_'||t.id and b.installation_ref=i.installation_ref
   and b.service_binding_ref=t.service_binding_ref and b.service_instance_ref=t.service_instance_ref
   and b.owner_org_ref='re8ch' and b.provider_kind='openapi' and b.state='pending'
   and b.ready_at is null and b.revoked_at is null
 returning b.binding_ref
)
select count(*) promoted from bindings having count(*)=2
\gset
\unset actor
\unset subject_sha256
\unset sellers
reset role;
do $$begin
 if (select count(*) from bifurcate_api.eighti_read_grants() g
     join bifurcate_api.active_openapi_operations('re8ch') o using(binding_ref,revision_ref,tool_ref,audience)
     cross join lateral bifurcate_api.resolve_tool_invocation(g.binding_ref,'re8ch') t
     where g.tenant='re8ch' and g.owner_org='8iops' and o.owner_org_ref='8iops' and o.method='get'
       and t.owner_org_ref=g.owner_org and t.active_org_ref=g.tenant and t.tool_ref=g.tool_ref
       and t.provider_audience=g.audience and t.allowed_scopes=jsonb_build_array(g.scope)
       and o.scopes=t.allowed_scopes and g.audience='https://eighti.service.re8ch.com'
       and (g.binding_ref,g.tool_ref,g.scope,o.path) in (
        ('toolbind_5c8165ce441662f4e7a778eba1351790','tool://8iops/agent-directory','agents.read','/v1/agents'),
        ('toolbind_fd25a6809000bfe232debf434f9a7653','tool://8iops/tool-catalog','catalog.read','/v1/catalog')
       ))<>2 or to_timestamp(@observed@)<clock_timestamp()-interval '5 minutes'
 then raise exception 'exact grant readback failed'; end if;
end$$;
\echo 'Checked exact runtime evidence' @receipt@
@finish@
