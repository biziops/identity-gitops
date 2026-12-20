begin;
set local lock_timeout='10s';
set local statement_timeout='45s';
lock table core.organization_members,core.managed_admin_agent_targets,
 core.managed_admin_agent_authorizations,core.agent_session_bootstraps,
 core.tenant_agent_grants,core.platform_session_entitlements in share row exclusive mode;

-- Keep SQL073 targets and their historical foreign keys intact. No delegated
-- account can inherit this exception by changing its email or tenant.
create table core.centurion_retirement_115 (
 user_id uuid primary key references core.managed_admin_agent_targets(user_id),
 email text not null unique, retired_at timestamptz not null default now()
);
alter table core.centurion_retirement_115 owner to supabase_admin;
revoke all on core.centurion_retirement_115 from public,anon,authenticated,service_role;
insert into core.centurion_retirement_115(user_id,email) values
  ('a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd'::uuid,'aurora@re8ch.com'),
  ('789281c2-4061-4e77-b9fd-39d7cec19a86'::uuid,'eclipse@re8ch.com'),
  ('01c1f48a-4dbb-41c3-b40f-91eaf95601d3'::uuid,'magnetar@re8ch.com'),
  ('684ba73e-9b76-4304-a596-b1b79369503c'::uuid,'nebula@re8ch.com'),
  ('c0205824-f743-4fb2-829e-fc5787c37332'::uuid,'pulsar@re8ch.com'),
  ('45904ee8-df18-48f2-b5aa-0366a8631a47'::uuid,'quasar@re8ch.com'),
  ('c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82'::uuid,'redshift@re8ch.com'),
  ('8336188a-26d4-4f98-98e8-04a4afda6bd3'::uuid,'solaris@re8ch.com'),
  ('89231e9b-a323-4034-80a3-c04e068269f7'::uuid,'supernova@re8ch.com'),
  ('719d72b1-ce78-467a-9cdf-76c852ebf379'::uuid,'zenith@re8ch.com');

do $$
declare seats int; owners int;
begin
 select count(*) into seats from core.centurion_retirement_115 c
 join core.managed_admin_agent_targets t using(user_id,email)
 join auth.users u on u.id=c.user_id and u.email=c.email
 join core.organization_members a on a.user_id=u.id and a.tenant_ref='admin' and a.role='admin' and a.status='active'
 join core.organization_members m on m.user_id=u.id and m.tenant_ref='re8ch' and m.role='member' and m.status='active'
 join core.organizations o on o.tenant_ref=m.tenant_ref and o.kind='enterprise' and o.status='active'
 where u.deleted_at is null and u.email_confirmed_at is not null;
 if seats<>10 then raise exception 'expected 10 confirmed SQL073 admins and re8ch members, matched %',seats; end if;
 if not exists(select from core.organization_members m where m.tenant_ref='admin'
  and m.status='active' and m.role in ('admin','owner')
  and not exists(select from core.managed_admin_agent_targets t where t.user_id=m.user_id)) then
  raise exception 'no independent administrator remains';
 end if;
 select count(*) into owners from core.organization_members o join auth.users u on u.id=o.user_id
 where o.role='owner' and o.status='active' and o.tenant_ref='re8ch'
 and u.deleted_at is null and u.email_confirmed_at is not null
 and not exists(select from core.managed_admin_agent_targets t where t.user_id=o.user_id);
 raise notice 'Verified SQL073 subjects %, eligible re8ch owners %',seats,owners;
end $$;

update core.managed_admin_agent_authorizations a set state='revoked',version=version+1
 from core.centurion_retirement_115 c where a.user_id=c.user_id and a.state not in ('revoked','cancelled');
update core.tenant_agent_grants g set revoked_at=clock_timestamp()
 from core.centurion_retirement_115 c where g.subject_id=c.user_id and g.revoked_at is null;
with retired as (
 update core.agent_session_bootstraps b set state='revoked',updated_at=clock_timestamp()
 from core.centurion_retirement_115 c where b.user_id=c.user_id and b.state<>'revoked'
 returning b.user_id,b.actor_id,b.target
)
insert into core.agent_session_bootstrap_events(user_id,actor_id,target,action)
 select user_id,actor_id,target,'retired-115' from retired;
update core.platform_session_entitlements e set allowed=false,decided_at=clock_timestamp()
 from core.centurion_retirement_115 c where e.user_id=c.user_id and e.allowed;
update core.organization_members m set role='member',status='suspended',updated_at=clock_timestamp()
 from core.centurion_retirement_115 c where m.user_id=c.user_id and m.tenant_ref='admin';
select auth.retire_centurion_sessions_115();

-- Historical managed and sandbox grants must never reactivate on replay.
create function core.centurion_retirement_guard() returns trigger language plpgsql
 security definer set search_path=pg_catalog,pg_temp as $$
begin
 if exists(select from core.centurion_retirement_115 where user_id=new.user_id) then
  raise exception 'Centurion legacy authority retired' using errcode='42501';
 end if;
 return new;
end $$;
alter function core.centurion_retirement_guard() owner to supabase_admin;
revoke all on function core.centurion_retirement_guard() from public,anon,authenticated,service_role;
create trigger centurion_no_admin before insert or update on core.organization_members
 for each row when(new.tenant_ref='admin' and new.status='active') execute function core.centurion_retirement_guard();
create trigger centurion_no_legacy_grant before insert or update on core.managed_admin_agent_authorizations
 for each row when(new.state not in ('revoked','cancelled')) execute function core.centurion_retirement_guard();
create trigger centurion_no_sandbox_bootstrap before insert or update on core.agent_session_bootstraps
 for each row when(new.state<>'revoked') execute function core.centurion_retirement_guard();
create trigger centurion_no_platform_session before insert or update on core.platform_session_entitlements
 for each row when(new.allowed) execute function core.centurion_retirement_guard();

create or replace view core.eligible_agent_device_keys as
 select k.* from core.agent_device_keys k
 join auth.users u on u.id=k.subject_id and u.deleted_at is null and u.email_confirmed_at is not null
 join core.organization_members m on m.user_id=k.subject_id and m.tenant_ref='re8ch'
  and m.status='active' and m.updated_at=k.member_generation
 where k.revoked_at is null and k.valid_until>clock_timestamp()
 and not exists(select from core.organization_members where user_id=k.subject_id and tenant_ref='admin' and status='active')
 and not exists(select from core.managed_admin_agent_targets where user_id=k.subject_id
  and not exists(select from core.centurion_retirement_115 c where c.user_id=u.id and c.email=u.email));
create or replace view core.agent_enrollment_members as
 select m.user_id,m.updated_at,m.role
 from core.organization_members m
 join core.organizations o on o.tenant_ref=m.tenant_ref and o.kind='enterprise' and o.status='active'
 join auth.users u on u.id=m.user_id and u.deleted_at is null and u.email_confirmed_at is not null
 where m.tenant_ref='re8ch' and m.status='active'
 and not exists(select from core.managed_admin_agent_targets a where a.user_id=m.user_id
  and not exists(select from core.centurion_retirement_115 c where c.user_id=u.id and c.email=u.email));
do $$ begin
 if (select count(*) from core.agent_enrollment_members m join core.centurion_retirement_115 c using(user_id) where m.role='member')<>10
 or exists(select from core.organization_members m join core.centurion_retirement_115 c using(user_id)
  where m.tenant_ref='admin' and m.status='active')
 or exists(select from core.managed_admin_agent_authorizations a join core.centurion_retirement_115 c using(user_id)
  where a.state not in ('cancelled','revoked')) then raise exception 'retirement invariant failed'; end if;
end $$;
notify pgrst, 'reload schema';
commit;
