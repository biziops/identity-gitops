-- Run only after GoTrue has initialized a fresh identity database.
-- Never run this migration against the legacy RE8CH auth database.
begin;

create extension if not exists pgcrypto with schema public;
create extension if not exists citext with schema public;
create extension if not exists pg_trgm with schema public;

create schema if not exists core;
create schema if not exists audit;

create table if not exists core.legacy_user_ids (
  legacy_user_id bigint primary key,
  user_id uuid not null unique references auth.users(id) on delete restrict,
  migrated_at timestamptz not null default now()
);

create table if not exists core.organizations (
  tenant_ref text primary key check (tenant_ref ~ '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'),
  display_name text not null,
  identity_ref text not null unique,
  status text not null default 'active' check (status in ('active', 'suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists organizations_display_name_trgm
  on core.organizations using gin (display_name gin_trgm_ops);

create table if not exists core.organization_members (
  tenant_ref text not null references core.organizations(tenant_ref) on delete restrict,
  user_id uuid not null references auth.users(id) on delete restrict,
  role text not null check (role in ('owner', 'admin', 'member', 'billing')),
  status text not null default 'active' check (status in ('invited', 'active', 'suspended')),
  invited_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (tenant_ref, user_id)
);
create index if not exists organization_members_user_active
  on core.organization_members(user_id, tenant_ref) where status = 'active';

create table if not exists core.groups (
  id uuid primary key default gen_random_uuid(),
  tenant_ref text not null references core.organizations(tenant_ref) on delete restrict,
  name citext not null,
  created_at timestamptz not null default now(),
  unique(tenant_ref, name),
  unique(id, tenant_ref)
);
create table if not exists core.group_members (
  group_id uuid not null references core.groups(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete restrict,
  primary key(group_id, user_id)
);
create index if not exists group_members_user_idx on core.group_members(user_id);

create table if not exists core.role_bindings (
  id uuid primary key default gen_random_uuid(),
  tenant_ref text not null references core.organizations(tenant_ref) on delete restrict,
  group_id uuid,
  user_id uuid references auth.users(id) on delete restrict,
  role text not null check (role in ('owner', 'admin', 'operator', 'viewer', 'billing')),
  scope_type text not null check (scope_type in ('tenant', 'project', 'resource')),
  scope_ref text not null,
  created_at timestamptz not null default now(),
  check ((group_id is null) <> (user_id is null)),
  foreign key (group_id, tenant_ref) references core.groups(id, tenant_ref)
);
create unique index if not exists role_bindings_user_unique
  on core.role_bindings(tenant_ref, user_id, role, scope_type, scope_ref) where user_id is not null;
create unique index if not exists role_bindings_group_unique
  on core.role_bindings(tenant_ref, group_id, role, scope_type, scope_ref) where group_id is not null;

create table if not exists core.product_accounts (
  product text not null,
  product_user_id text not null,
  user_id uuid not null references auth.users(id) on delete restrict,
  tenant_ref text references core.organizations(tenant_ref) on delete restrict,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key(product, product_user_id)
);
create index if not exists product_accounts_user_idx on core.product_accounts(user_id);

create table if not exists core.legacy_external_identities (
  provider text not null,
  external_issuer text not null,
  external_subject text not null,
  user_id uuid not null references auth.users(id) on delete restrict,
  email text,
  email_verified boolean not null default false,
  primary key(provider, external_issuer, external_subject)
);
create index if not exists legacy_external_identities_user_idx
  on core.legacy_external_identities(user_id);

create table if not exists audit.identity_events (
  id bigint generated always as identity primary key,
  occurred_at timestamptz not null default now(),
  actor_id uuid references auth.users(id) on delete set null,
  tenant_ref text,
  event_type text not null,
  subject_id uuid,
  details jsonb not null default '{}'::jsonb
);
create index if not exists identity_events_tenant_time
  on audit.identity_events(tenant_ref, occurred_at desc);

-- GoTrue owns auth. Only expose intentionally reviewed API objects.
revoke all on schema core, audit from public, anon, authenticated;
revoke all on all tables in schema core, audit from public, anon, authenticated;

create schema if not exists api;
create or replace function api.current_user_id() returns uuid
language sql stable set search_path = pg_catalog, pg_temp
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

create or replace function api.my_organizations()
returns table(tenant_ref text, display_name text, role text)
language sql stable security invoker set search_path = pg_catalog, pg_temp
as $$
  select o.tenant_ref, o.display_name, m.role
  from core.organization_members m
  join core.organizations o on o.tenant_ref = m.tenant_ref
  where m.user_id = api.current_user_id()
    and m.status = 'active' and o.status = 'active'
$$;

alter table core.organizations enable row level security;
alter table core.organization_members enable row level security;
create policy organizations_member_select on core.organizations for select to authenticated
  using (status = 'active' and exists (
    select 1 from core.organization_members m
    where m.tenant_ref = organizations.tenant_ref
      and m.user_id = api.current_user_id() and m.status = 'active'
  ));
create policy organization_members_self_select on core.organization_members for select to authenticated
  using (user_id = api.current_user_id());
grant usage on schema core, api to authenticated;
grant select on core.organizations, core.organization_members to authenticated;
grant execute on function api.current_user_id(), api.my_organizations() to authenticated;

-- Studio's pg-meta connection uses supabase_admin. It owns RE8CH business
-- schemas, while GoTrue continues to own auth. The one-shot importer connects
-- as supabase_auth_admin and receives only the core writes it needs.
alter schema core owner to supabase_admin;
alter schema audit owner to supabase_admin;
alter schema api owner to supabase_admin;
alter table core.legacy_user_ids owner to supabase_admin;
alter table core.organizations owner to supabase_admin;
alter table core.organization_members owner to supabase_admin;
alter table core.groups owner to supabase_admin;
alter table core.group_members owner to supabase_admin;
alter table core.role_bindings owner to supabase_admin;
alter table core.product_accounts owner to supabase_admin;
alter table core.legacy_external_identities owner to supabase_admin;
alter table audit.identity_events owner to supabase_admin;
alter function api.current_user_id() owner to supabase_admin;
alter function api.my_organizations() owner to supabase_admin;
grant usage on schema core to supabase_auth_admin;
grant select, insert on core.legacy_user_ids, core.organizations,
  core.organization_members, core.product_accounts,
  core.legacy_external_identities to supabase_auth_admin;
grant usage on schema auth to supabase_admin;
grant select on auth.users, auth.identities to supabase_admin;

commit;
