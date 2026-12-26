-- Render first. The audited caller provides the authenticated subject digest.
\set ON_ERROR_STOP on
\set QUIET 1
\set VERBOSITY terse
\connect re8ch_identity
begin isolation level repeatable read read only;
set local statement_timeout='10s';
set local search_path=pg_catalog,pg_temp;
with authenticated as (
 select u.id
 from auth.users u
 join core.organizations personal on personal.personal_owner_id=u.id
    and personal.tenant_ref='personal-'||u.id::text and personal.kind='personal' and personal.status='active'
 join core.organization_members own on own.tenant_ref=personal.tenant_ref
    and own.user_id=u.id and own.status='active' and own.role='owner'
 join core.user_active_organizations context on context.user_id=u.id and context.tenant_ref='admin'
 where current_database()='re8ch_identity' and session_user='supabase_admin' and not pg_is_in_recovery()
   and u.deleted_at is null and (u.banned_until is null or u.banned_until<=now())
   and encode(sha256(convert_to(u.id::text,'UTF8')),'hex')=:'subject_sha256'
   and not exists(
     select from (values ('admin'),('8iops'),('re8ch')) t(org)
     where not exists(
       select from core.organization_members m join core.organizations o using(tenant_ref)
       where m.user_id=u.id and m.tenant_ref=t.org and m.membership_source='manual'
         and m.role in ('owner','admin') and m.status='active' and o.status='active'
         and (t.org<>'8iops' or o.kind='enterprise') and core.can_manage_org(u.id,t.org,false)))
)
select min(id::text) actor,array[:'subject_sha256'] sellers,clock_timestamp() checked_at
from authenticated having count(*)=1
\gset
rollback;

\connect re8ch_billing
begin isolation level serializable;
set local lock_timeout='3s';
set local statement_timeout='15s';
set local search_path=pg_catalog,pg_temp;
set local role re8ch_billing_migrator;
do $$begin
 if current_database()<>'re8ch_billing' or session_user<>'supabase_admin'
   or current_user<>'re8ch_billing_migrator' or pg_is_in_recovery()
   or not pg_has_role('re8ch_billing_owner','USAGE')
   or not has_table_privilege(current_user,'bifurcate.tool_audiences','INSERT')
 then raise exception 'unexpected supplier'; end if;
end $$;
-- Serialize concurrent approval attempts. The immutable references include
-- the exact publication, revision, source binding and approving subject.
select pg_advisory_xact_lock(hashtextextended('8iops:re8ch:audience:v1',0)) as locked
\gset
@checks@, authority as (
 select '8iops'::text active_org,'re8ch'::text target,:'actor'::uuid manager
 where :'checked_at'::timestamptz between clock_timestamp()-interval '60 seconds' and clock_timestamp()
   and encode(sha256(convert_to(:'actor','UTF8')),'hex')=:'subject_sha256'
), approved as (
 select p.publication_ref,a.target,a.manager,
  'toolaud_'||left(encode(sha256(convert_to(jsonb_build_array(
    'supplier-audience-v1',a.active_org,a.target,a.manager,p.service,
    p.publication_ref,p.revision_ref,p.binding_ref)::text,'UTF8')),'hex'),32) ref
 from facts f join proof p using(service) cross join authority a
 join bifurcate.tool_publications pub on pub.publication_ref=p.publication_ref
    and pub.owner_org_ref=a.active_org and pub.created_by_subject=a.manager
 where f.source_valid and f.subscription_valid and f.no_pending and f.not_installed
), decision as (
 select p.*,a.audience_ref is null missing,
  a.audience_ref=p.ref and a.audience_kind='organization' and a.state='active'
    and a.approved_by_subject=p.manager and a.requested_by_subject=p.manager
    and a.approved_at is not null and a.revoked_at is null exact
 from approved p left join bifurcate.tool_audiences a
 on a.publication_ref=p.publication_ref and a.target_org_ref=p.target
), batch as (
 select count(*)=2 and count(distinct publication_ref)=2 complete,
    bool_and(missing) fresh,bool_and(not missing and exact is true) replay from decision
), inserted as (
 insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,
    requested_by_subject,approved_by_subject,approved_at,state)
 select d.ref,d.publication_ref,d.target,'organization',d.manager,d.manager,statement_timestamp(),'active'
 from decision d cross join batch b where b.complete and b.fresh
 returning *
)
select case when b.complete and b.replay then 'replay' else 'approved' end result
 from batch b where b.complete and (b.replay or (b.fresh and
  (select count(*) from inserted i join decision d on d.ref=i.audience_ref
    and d.publication_ref=i.publication_ref and d.target=i.target_org_ref
    and d.manager=i.approved_by_subject and d.manager=i.requested_by_subject
    where i.audience_kind='organization' and i.state='active' and i.revoked_at is null
      and i.approved_at is not null)=2))
\gset
\unset actor
\unset sellers
\unset subject_sha256
\echo 'Re8ch audience decision for two 8i services' :result
@finish@
