-- Apply after 025_supabase_identity_core.sql as the identity database owner.
-- Authorization is stored only in core.organization_members. Existing group
-- grants are expanded to individual members before the old grant tables go.
begin;

alter table core.organizations
  add column if not exists kind text not null default 'enterprise',
  add column if not exists parent_ref text,
  add column if not exists personal_owner_id uuid;
alter table core.organizations
  add constraint organizations_kind_check check (kind in ('system', 'enterprise', 'personal')),
  add constraint organizations_parent_fk foreign key (parent_ref)
    references core.organizations(tenant_ref) on delete restrict,
  add constraint organizations_personal_owner_fk foreign key (personal_owner_id)
    references auth.users(id) on delete restrict,
  add constraint organizations_personal_shape_check check (
    (kind = 'personal') = (personal_owner_id is not null)
  );
create unique index if not exists organizations_one_personal_per_user
  on core.organizations(personal_owner_id) where personal_owner_id is not null;

insert into core.organizations(tenant_ref, display_name, identity_ref, kind)
values ('admin', 'RE8CH Admin', 're8ch:system:admin', 'system')
on conflict (tenant_ref) do update set kind = 'system', parent_ref = null;
update core.organizations set parent_ref = 'admin'
where tenant_ref <> 'admin' and parent_ref is null;

alter table core.organization_members
  add column if not exists permissions jsonb not null default '[]'::jsonb;
alter table core.organization_members
  add constraint organization_members_permissions_array check (jsonb_typeof(permissions) = 'array');

-- Preserve direct and group grants as explicit grants on the existing member.
-- An orphan binding cannot be represented safely and aborts the migration.
do $$
begin
  if exists (
    with grants as (
      select b.tenant_ref, coalesce(b.user_id, gm.user_id) user_id
      from core.role_bindings b
      left join core.group_members gm on gm.group_id = b.group_id
    )
    select 1 from grants g left join core.organization_members m
      on m.tenant_ref = g.tenant_ref and m.user_id = g.user_id
    where g.user_id is null or m.user_id is null
  ) then
    raise exception 'unmappable role binding: repair membership before consolidation';
  end if;
end $$;
with expanded as (
  select b.tenant_ref, coalesce(b.user_id, gm.user_id) user_id,
    jsonb_build_object('role', b.role, 'scopeType', b.scope_type,
                       'scopeRef', b.scope_ref) permission
  from core.role_bindings b
  left join core.group_members gm on gm.group_id = b.group_id
), aggregated as (
  select tenant_ref, user_id, jsonb_agg(distinct permission) grants
  from expanded group by tenant_ref, user_id
)
update core.organization_members m
set permissions = m.permissions || a.grants, updated_at = now()
from aggregated a
where m.tenant_ref = a.tenant_ref and m.user_id = a.user_id;

drop table core.role_bindings;
drop table core.group_members;
drop table core.groups;

create or replace function core.ensure_personal_organization(p_user_id uuid)
returns void language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_ref text := 'personal-' || p_user_id::text;
begin
  insert into core.organizations(tenant_ref, display_name, identity_ref,
                                 kind, parent_ref, personal_owner_id)
  values (v_ref, 'Personal', 're8ch:personal:' || p_user_id::text,
          'personal', 'admin', p_user_id)
  on conflict (tenant_ref) do nothing;
  insert into core.organization_members(tenant_ref, user_id, role, status)
  values (v_ref, p_user_id, 'owner', 'active')
  on conflict (tenant_ref, user_id) do nothing;
end $$;
alter function core.ensure_personal_organization(uuid) owner to supabase_admin;

create or replace function core.create_personal_organization_on_signup()
returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  perform core.ensure_personal_organization(new.id);
  return new;
end $$;
alter function core.create_personal_organization_on_signup() owner to supabase_admin;
drop trigger if exists identity_personal_organization on auth.users;
create trigger identity_personal_organization after insert on auth.users
  for each row execute function core.create_personal_organization_on_signup();
do $$ declare v_id uuid; begin
  for v_id in select id from auth.users loop
    perform core.ensure_personal_organization(v_id);
  end loop;
end $$;

-- This is a one-time verified identity match. Email alone never confers admin
-- rights during subsequent sign-ins or email changes.
do $$
begin
  if (select count(*) from auth.users u where lower(u.email) = 'harry@re8ch.com'
      and u.email_confirmed_at is not null) <> 1 then
    raise exception 'verified harry@re8ch.com identity required before admin bootstrap';
  end if;
  insert into core.organization_members(tenant_ref, user_id, role, status)
  select 'admin', u.id, 'owner', 'active' from auth.users u
  where lower(u.email) = 'harry@re8ch.com' and u.email_confirmed_at is not null
  on conflict (tenant_ref, user_id) do nothing;
end $$;

create or replace function api.my_organizations()
returns table(tenant_ref text, display_name text, role text)
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select o.tenant_ref, o.display_name, m.role
  from core.organization_members m
  join core.organizations o on o.tenant_ref = m.tenant_ref
  where m.user_id = api.current_user_id()
    and m.status = 'active' and o.status = 'active' and o.kind <> 'system'
$$;

-- PostgREST is configured with legacy GUCs disabled. Read the verified JWT
-- claims object rather than the obsolete request.jwt.claim.sub setting.
create or replace function api.current_user_id() returns uuid
language sql stable set search_path = pg_catalog, pg_temp as $$
  select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid
$$;

create or replace function core.is_platform_admin(p_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select exists(select 1 from core.organization_members
    where tenant_ref = 'admin' and user_id = p_user_id
      and role in ('owner', 'admin') and status = 'active')
$$;
alter function core.is_platform_admin(uuid) owner to supabase_admin;
revoke all on function core.is_platform_admin(uuid) from public;

create or replace function core.require_admin_step_up()
returns void language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
begin
  if coalesce(current_setting('request.jwt.claims', true)::jsonb ->> 'aal', '') <> 'aal2' then
    raise exception 'verify your authenticator before this admin action'
      using errcode = '42501';
  end if;
end $$;
alter function core.require_admin_step_up() owner to supabase_admin;
revoke all on function core.require_admin_step_up() from public;

create or replace function api.identity_center()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id(); v_orgs jsonb;
begin
  if v_user is null then raise exception 'authentication required' using errcode = '28000'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'tenantRef', o.tenant_ref, 'displayName', o.display_name,
    'kind', o.kind, 'role', m.role, 'permissions', m.permissions)
    order by o.kind, o.display_name), '[]'::jsonb) into v_orgs
  from core.organization_members m join core.organizations o using (tenant_ref)
  where m.user_id = v_user and m.status = 'active' and o.status = 'active';
  return jsonb_build_object('organizations', v_orgs,
    'platformAdmin', core.is_platform_admin(v_user));
end $$;
alter function api.identity_center() owner to supabase_admin;

create or replace function api.create_organization(p_tenant_ref text, p_display_name text)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id();
begin
  if v_user is null then raise exception 'authentication required' using errcode = '28000'; end if;
  if p_tenant_ref is null or p_tenant_ref !~ '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'
      or p_tenant_ref in ('admin', 're8ch') or p_tenant_ref like 'personal-%'
      or length(p_tenant_ref) > 80 then
    raise exception 'invalid organization reference';
  end if;
  if nullif(btrim(p_display_name), '') is null or length(p_display_name) > 120 then
    raise exception 'invalid organization name';
  end if;
  insert into core.organizations(tenant_ref, display_name, identity_ref, kind, parent_ref)
  values (p_tenant_ref, btrim(p_display_name), 're8ch:org:' || p_tenant_ref,
          'enterprise', 'admin');
  insert into core.organization_members(tenant_ref, user_id, role, status)
  values (p_tenant_ref, v_user, 'owner', 'active');
  return jsonb_build_object('tenantRef', p_tenant_ref, 'displayName', btrim(p_display_name));
end $$;
alter function api.create_organization(text, text) owner to supabase_admin;

create or replace function api.set_organization_member(
  p_tenant_ref text, p_user_id uuid, p_role text, p_permissions jsonb default null
) returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_actor_role text; v_kind text;
        v_permissions jsonb;
begin
  if v_actor is null then raise exception 'authentication required' using errcode = '28000'; end if;
  select kind into v_kind from core.organizations
    where tenant_ref = p_tenant_ref and status = 'active';
  if v_kind is null then raise exception 'organization not found'; end if;
  if v_kind = 'personal' then raise exception 'personal organization membership is fixed'; end if;
  select role into v_actor_role from core.organization_members
    where tenant_ref = p_tenant_ref and user_id = v_actor and status = 'active';
  if not core.is_platform_admin(v_actor) and v_actor_role not in ('owner', 'admin') then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if p_tenant_ref = 'admin' and not core.is_platform_admin(v_actor) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if p_tenant_ref = 'admin' or core.is_platform_admin(v_actor) then
    perform core.require_admin_step_up();
  end if;
  if p_role not in ('owner', 'admin', 'member', 'billing')
      or (p_role = 'owner' and v_actor_role <> 'owner' and not core.is_platform_admin(v_actor)) then
    raise exception 'invalid role';
  end if;
  select coalesce(p_permissions, m.permissions, '[]'::jsonb) into v_permissions
  from (select permissions from core.organization_members
        where tenant_ref = p_tenant_ref and user_id = p_user_id) m;
  v_permissions := coalesce(v_permissions, p_permissions, '[]'::jsonb);
  if jsonb_typeof(v_permissions) <> 'array' then
    raise exception 'invalid permissions';
  end if;
  if jsonb_array_length(v_permissions) > 100
      or exists(select 1 from jsonb_array_elements(v_permissions) g
        where jsonb_typeof(g) <> 'object'
          or coalesce(g->>'role','') not in ('owner','admin','operator','viewer','billing')
          or coalesce(g->>'scopeType','') not in ('tenant','project','resource')
          or nullif(g->>'scopeRef','') is null) then
    raise exception 'invalid permissions';
  end if;
  if v_actor_role <> 'owner' and not core.is_platform_admin(v_actor)
     and exists(select 1 from jsonb_array_elements(v_permissions) g
                where g->>'role' = 'owner') then
    raise exception 'only an owner can assign owner permissions';
  end if;
  if not exists(select 1 from auth.users where id = p_user_id) then
    raise exception 'user not found';
  end if;
  insert into core.organization_members(tenant_ref, user_id, role, status,
                                        permissions, invited_by)
  values (p_tenant_ref, p_user_id, p_role, 'active', v_permissions, v_actor)
  on conflict (tenant_ref, user_id) do update set role = excluded.role,
    status = excluded.status, permissions = excluded.permissions,
    invited_by = excluded.invited_by, updated_at = now();
  return jsonb_build_object('tenantRef', p_tenant_ref, 'userId', p_user_id,
                            'role', p_role, 'permissions', v_permissions);
end $$;
alter function api.set_organization_member(text, uuid, text, jsonb) owner to supabase_admin;

create or replace function api.admin_directory(
  p_limit integer default 50, p_offset integer default 0, p_query text default null
)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_orgs jsonb; v_users jsonb;
begin
  if not core.is_platform_admin(v_actor) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  perform core.require_admin_step_up();
  if p_limit < 1 or p_limit > 100 or p_offset < 0 then raise exception 'invalid pagination'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'tenantRef', tenant_ref, 'displayName', display_name, 'kind', kind,
    'status', status) order by created_at), '[]'::jsonb) into v_orgs
  from (select tenant_ref, display_name, kind, status, created_at
        from core.organizations where parent_ref = 'admin' and kind = 'enterprise'
          and (nullif(btrim(p_query), '') is null or
               lower(display_name) like '%' || lower(btrim(p_query)) || '%' or
               tenant_ref like '%' || lower(btrim(p_query)) || '%')
        order by created_at limit p_limit offset p_offset) o;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'email', email, 'createdAt', created_at) order by created_at),
    '[]'::jsonb) into v_users
  from (select id, email, created_at from auth.users
        where nullif(btrim(p_query), '') is null or
              lower(email) like '%' || lower(btrim(p_query)) || '%'
        order by created_at limit p_limit offset p_offset) u;
  return jsonb_build_object('organizations', v_orgs, 'users', v_users);
end $$;
alter function api.admin_directory(integer, integer, text) owner to supabase_admin;

create table if not exists core.account_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  request_type text not null check (request_type in ('export', 'delete')),
  status text not null default 'pending'
    check (status in ('pending', 'in_progress', 'completed', 'rejected')),
  note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  handled_by uuid references auth.users(id) on delete set null
);
create unique index if not exists account_requests_one_open_request
  on core.account_requests(user_id, request_type)
  where status in ('pending', 'in_progress');
alter table core.account_requests owner to supabase_admin;
revoke all on core.account_requests from public, anon, authenticated;

create or replace function api.request_account_action(p_request_type text)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id(); v_request core.account_requests;
begin
  if v_user is null then raise exception 'authentication required' using errcode = '28000'; end if;
  if p_request_type not in ('export', 'delete') then raise exception 'invalid request type'; end if;
  insert into core.account_requests(user_id, request_type)
  values (v_user, p_request_type)
  on conflict (user_id, request_type) where status in ('pending', 'in_progress')
  do update set updated_at = core.account_requests.updated_at
  returning * into v_request;
  return jsonb_build_object('id', v_request.id, 'type', v_request.request_type,
                            'status', v_request.status, 'createdAt', v_request.created_at);
end $$;
alter function api.request_account_action(text) owner to supabase_admin;

create or replace function api.my_account_requests()
returns jsonb language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'type', request_type,
    'status', status, 'createdAt', created_at, 'updatedAt', updated_at)
    order by created_at desc), '[]'::jsonb)
  from core.account_requests where user_id = api.current_user_id()
$$;
alter function api.my_account_requests() owner to supabase_admin;

create or replace function api.admin_account_requests()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_items jsonb;
begin
  if not core.is_platform_admin(api.current_user_id()) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  perform core.require_admin_step_up();
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'userId', r.user_id,
    'email', u.email, 'type', r.request_type, 'status', r.status,
    'createdAt', r.created_at) order by r.created_at), '[]'::jsonb)
    into v_items from core.account_requests r join auth.users u on u.id = r.user_id
    where r.status in ('pending', 'in_progress');
  return v_items;
end $$;
alter function api.admin_account_requests() owner to supabase_admin;

revoke all on function api.identity_center(), api.create_organization(text, text),
  api.set_organization_member(text, uuid, text, jsonb),
  api.admin_directory(integer, integer, text), api.request_account_action(text),
  api.my_account_requests(), api.admin_account_requests() from public, anon;
grant execute on function api.identity_center(), api.create_organization(text, text),
  api.set_organization_member(text, uuid, text, jsonb),
  api.admin_directory(integer, integer, text), api.request_account_action(text),
  api.my_account_requests(), api.admin_account_requests() to authenticated;

commit;
