-- Only an authenticated Re8ch manager may request this pair. Reuse the full
-- paired identity and #689 authorization predicates, with no default buyer.
@identity@
\connect re8ch_billing
begin isolation level serializable;
set local lock_timeout='3s';
set local statement_timeout='15s';
set local search_path=pg_catalog,pg_temp;
set local role re8ch_billing_migrator;
select pg_advisory_xact_lock(hashtextextended('eighti-re8ch-install-v1',0));
do $$begin
 if current_database()<>'re8ch_billing' or session_user<>'supabase_admin'
    or current_user<>'re8ch_billing_migrator' or pg_is_in_recovery()
    or not pg_has_role('re8ch_billing_owner','USAGE')
 then raise exception 'unexpected installation authority'; end if;
end $$;
@facts@,
targets as (
 select p.*,a.audience_ref,b.service_instance_ref,b.service_binding_ref,
  left(encode(sha256(convert_to('eighti-re8ch-install-v1:re8ch:'||p.service,'UTF8')),'hex'),32) id
 from proof p join decision d using(publication_ref) join bifurcate.tool_audiences a using(publication_ref)
 join bifurcate.ready_tool_bindings b using(publication_ref,revision_ref,binding_ref)
 where d.exact and d.ref=a.audience_ref and a.target_org_ref='re8ch' and a.audience_kind='organization'
   and a.state='active' and a.revoked_at is null and a.approved_at is not null
   and (select count(*)=2 and bool_and(source_valid and subscription_valid and no_pending
                                         and audience_approved and not_installed) from facts)
), installations as (
 insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,
                                            revision_ref,installed_by_subject,state)
 select 'toolins_'||id,audience_ref,publication_ref,'re8ch',revision_ref, :'actor'::uuid,'pending'
 from targets returning installation_ref
), bindings as (
 insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,
                                     service_binding_ref,provider_kind,state)
 select 'toolbind_'||t.id,i.installation_ref,'re8ch',t.service_instance_ref,t.service_binding_ref,'openapi','pending'
 from installations i join targets t on i.installation_ref='toolins_'||t.id
 returning binding_ref
)
select count(*)=2 as staged from bindings
\gset
\unset actor
\unset subject_sha256
\unset sellers
\if :staged
commit;
\echo 'Both installations and bindings pending. No runtime authorization issued.'
\else
do $$begin raise exception 'Re8ch pending installation blocked by preflight'; end$$;
\endif
