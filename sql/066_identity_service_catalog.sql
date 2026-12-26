-- Identity owns the stable service-class registry. Entitlements remain in the
-- tenant control plane and prices remain in Billing.
begin;

create table if not exists core.service_classes (
  service_class text primary key check (service_class ~ '^[a-z][a-z0-9.-]{2,127}$'),
  display_name text not null check (length(btrim(display_name)) between 1 and 120),
  description text not null default '' check (length(description) <= 2000),
  adapter text not null check (adapter ~ '^[a-z][a-z0-9-]{2,127}$'),
  plans jsonb not null check (jsonb_typeof(plans) = 'array'),
  binding_types jsonb not null check (jsonb_typeof(binding_types) = 'array'),
  lifecycle text not null check (lifecycle in ('published','paused','retired')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table core.service_classes owner to supabase_admin;
alter table core.service_classes enable row level security;
revoke all on core.service_classes from public, anon, authenticated;
do $$ begin
  if exists(select 1 from pg_roles where rolname='service_role') then
    execute 'revoke all on core.service_classes from service_role';
  end if;
end $$;

insert into core.service_classes(service_class,display_name,description,adapter,plans,binding_types,lifecycle)
values('application.ledger.v1','Ledger',
  'Access to the retained RE8CH Ledger runtime without transferring runtime or data ownership.',
  'existing-ledger-access','["managed-access"]','["endpoint:oauth"]','published')
on conflict(service_class) do update set
  display_name=excluded.display_name,description=excluded.description,adapter=excluded.adapter,
  plans=excluded.plans,binding_types=excluded.binding_types,lifecycle=excluded.lifecycle,updated_at=now();

create or replace function public.tenant_service_catalog()
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'serviceClass',service_class,'displayName',display_name,'description',description,
    'adapter',adapter,'plans',plans,'bindingTypes',binding_types)
    order by service_class),'[]'::jsonb)
  from core.service_classes where lifecycle='published'
$$;
alter function public.tenant_service_catalog() owner to supabase_admin;
revoke all on function public.tenant_service_catalog() from public, anon;
grant execute on function public.tenant_service_catalog() to authenticated;
do $$ begin
  if exists(select 1 from pg_roles where rolname='service_role') then
    execute 'grant execute on function public.tenant_service_catalog() to service_role';
  end if;
end $$;

notify pgrst, 'reload schema';
commit;
