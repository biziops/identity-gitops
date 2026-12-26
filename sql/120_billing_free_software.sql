-- Run once against re8ch_billing. The BFF supplies executor observations, never user claims.
begin;
set local lock_timeout='4s';
set local statement_timeout='30s';
do $$
begin
  if current_database()<>'re8ch_billing' or pg_is_in_recovery()
    or current_user<>'supabase_admin' or not pg_has_role(current_user,'re8ch_billing_owner','SET')
    then raise exception 'unexpected billing target or operator'; end if;
end $$;
set local role re8ch_billing_owner;
set local search_path=pg_catalog,pg_temp;

alter table billing.price_versions
  drop constraint price_versions_fixed_amount_minor_check,
  add constraint price_versions_fixed_amount_minor_check check (fixed_amount_minor>=0);

create function billing.require_free_software() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare s billing.services;
begin
  if tg_table_name='price_components' then
    if exists(select from billing.price_versions where id=new.price_version_id and fixed_amount_minor=0)
      then raise exception 'free software cannot have metered components'; end if;
  else
    select * into strict s from billing.services where service_ref=new.service_ref for update;
    if s.service_kind<>'software' or s.pricing_mode<>'fixed' or
       (s.lifecycle='published' and s.provider_healthy)
       then raise exception 'free price requires unpublished fixed software'; end if;
  end if;
  return new;
end $$;
create trigger free_software_price before insert on billing.price_versions
  for each row when (new.fixed_amount_minor=0) execute function billing.require_free_software();
create trigger free_software_components before insert or update on billing.price_components
  for each row execute function billing.require_free_software();

create table billing.workload_health (
  service_ref text primary key references billing.services on delete cascade,
  owner_tenant_ref text not null, endpoint_ref text not null,
  resource_id uuid not null references billing.service_resources on delete cascade,
  namespace text not null, workload text not null, image text not null, generation bigint not null,
  actor uuid not null, verified_at timestamptz not null
);
revoke all on billing.workload_health from public,dbrole_readonly,dbrole_offline;

create function payment_api.billing_service_workload_health(
  p_actor uuid,p_manage_tenants text[],p_service_ref text,p_namespace text,p_workload text,
  p_image text,p_generation bigint) returns jsonb
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare s billing.services; r uuid; verified timestamptz; ref text;
begin
  select * into s from billing.services where service_ref=p_service_ref for update;
  if not found or p_actor is null or s.service_kind<>'software'
    or billing.tenant_can_manage(s.owner_tenant_ref,p_manage_tenants) is not true
    then raise exception 'service owner access denied'; end if;
  if coalesce(p_namespace,'') !~ '^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$'
     or coalesce(p_workload,'') !~ '^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$'
     or coalesce(p_image,'') !~ '^[^@[:space:]]+@sha256:[a-f0-9]{64}$'
     or coalesce(p_generation,0)<1 then raise exception 'invalid workload observation'; end if;
  ref := 'workload://' || p_namespace || '/' || p_workload;
  verified := clock_timestamp();
  insert into billing.service_resources(service_ref,provider_kind,provider_ref,resource_class,healthy,verified_at)
    values(p_service_ref,'bifurcate',ref,'compute.workload.v1',true,verified)
    on conflict(provider_kind,provider_ref) do update set healthy=true,verified_at=excluded.verified_at
      where billing.service_resources.service_ref=excluded.service_ref
        and billing.service_resources.resource_class=excluded.resource_class
    returning id into r;
  if r is null then raise exception 'resource belongs to a different service'; end if;
  insert into billing.workload_health values(p_service_ref,s.owner_tenant_ref,s.endpoint_ref,r,
    p_namespace,p_workload,p_image,p_generation,p_actor,verified)
  on conflict(service_ref) do update set owner_tenant_ref=excluded.owner_tenant_ref,
    endpoint_ref=excluded.endpoint_ref, resource_id=excluded.resource_id,
    namespace=excluded.namespace, workload=excluded.workload, image=excluded.image,
    generation=excluded.generation, actor=excluded.actor, verified_at=excluded.verified_at;
  return jsonb_build_object('service_ref',p_service_ref,'verified_at',verified,'healthy',true);
end $$;

create function billing.require_fresh_free_workload() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
begin
  if (select fixed_amount_minor from billing.price_versions where service_ref=new.service_ref
      and effective_at<=now() order by effective_at desc limit 1)=0 then
    if new.service_kind<>'software' or new.pricing_mode<>'fixed'
      then raise exception 'free price requires fixed software'; end if;
    if new.lifecycle='published' and new.provider_healthy and not exists(
      select from billing.workload_health h join billing.service_resources r on r.id=h.resource_id
      where h.service_ref=new.service_ref and h.owner_tenant_ref=new.owner_tenant_ref
        and h.endpoint_ref=new.endpoint_ref and r.service_ref=h.service_ref and r.healthy
        and r.verified_at=h.verified_at and h.verified_at>=clock_timestamp()-interval '5 minutes')
      then raise exception 'fresh workload verification required'; end if;
  end if;
  return new;
end $$;
create trigger free_workload_publish before update of lifecycle,provider_healthy,pricing_mode,endpoint_ref,owner_tenant_ref,service_kind
  on billing.services for each row execute function billing.require_fresh_free_workload();

revoke all on function billing.require_free_software(),billing.require_fresh_free_workload(),
 payment_api.billing_service_workload_health(uuid,text[],text,text,text,text,bigint)
 from public,dbrole_readonly,dbrole_offline;
grant execute on function payment_api.billing_service_workload_health(uuid,text[],text,text,text,text,bigint) to payment_app_rw;
do $$
begin
  if exists(select from pg_proc p cross join lateral aclexplode(p.proacl) a
    where p.oid='payment_api.billing_service_workload_health(uuid,text[],text,text,text,text,bigint)'::regprocedure
      and a.grantee not in (p.proowner,'payment_app_rw'::regrole))
    then raise exception 'unexpected health function grants'; end if;
end $$;
notify pgrst,'reload schema';
commit;
