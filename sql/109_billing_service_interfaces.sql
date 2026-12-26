-- Apply in re8ch_billing. Issuing organizations declare the API operations of a registered
-- service so Catalog can show them (biziops/identity-gitops#471). Declarations are descriptive:
-- they grant no access and change no price, entitlement or ledger state.
begin;
set local lock_timeout='3s';
set local role re8ch_billing_owner;

create function billing.service_interfaces_valid(p jsonb) returns boolean
language sql immutable set search_path=pg_catalog,pg_temp as $$
 select jsonb_typeof(p)='array' and jsonb_array_length(p)<=100 and not exists (
  select from jsonb_array_elements(p) e
  where jsonb_typeof(e)<>'object'
   or exists (select from jsonb_object_keys(e) k where k not in ('method','path','summary'))
   or jsonb_typeof(e->'method') is distinct from 'string'
   or e->>'method' not in ('GET','POST','PUT','PATCH','DELETE')
   or jsonb_typeof(e->'path') is distinct from 'string'
   or e->>'path' !~ '^/[A-Za-z0-9._~{}:/-]{0,255}$'
   or (e ? 'summary' and (jsonb_typeof(e->'summary')<>'string' or length(e->>'summary')>200)))
 and (select count(*)=count(distinct (e->>'method',e->>'path')) from jsonb_array_elements(p) e)
$$;

alter table billing.services
 add column interfaces jsonb not null default '[]'::jsonb
  check (billing.service_interfaces_valid(interfaces)),
 add column interface_source text
  check (interface_source is null or (interface_source ~ '^https://[^[:space:]]+$' and length(interface_source)<=500));

create function payment_api.billing_service_interfaces_set(p_actor uuid,p_manage_tenants text[],
  p_service_ref text,p_interfaces jsonb,p_source text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services;
begin
  if p_actor is null then raise exception 'actor required'; end if;
  select * into v_service from billing.services where service_ref=p_service_ref for update;
  if not found or not billing.tenant_can_manage(v_service.owner_tenant_ref,p_manage_tenants) then
    raise exception 'service owner access denied';
  end if;
  if not billing.service_interfaces_valid(coalesce(p_interfaces,'[]'::jsonb)) then
    raise exception 'invalid interface declaration';
  end if;
  update billing.services set interfaces=coalesce(p_interfaces,'[]'::jsonb),
    interface_source=nullif(p_source,''),updated_at=now()
   where service_ref=p_service_ref returning * into v_service;
  return jsonb_build_object('service_ref',v_service.service_ref,'interfaces',v_service.interfaces,
    'interface_source',v_service.interface_source,'updated_at',v_service.updated_at);
end $$;
revoke all on function payment_api.billing_service_interfaces_set(uuid,text[],text,jsonb,text) from public;
grant execute on function payment_api.billing_service_interfaces_set(uuid,text[],text,jsonb,text) to payment_app_rw;

-- Same reply as before plus the two declaration fields; signature and grants are unchanged.
create or replace function payment_api.billing_services_list(p_actor uuid,p_tenants text[])
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  with current_prices as (
    select distinct on (service_ref) * from billing.price_versions where effective_at<=now()
    order by service_ref,effective_at desc
  )
  select jsonb_build_object('items',coalesce(jsonb_agg(jsonb_build_object(
    'service_ref',s.service_ref,'owner_tenant_ref',s.owner_tenant_ref,'service_kind',s.service_kind,
    'name',s.name,'description',s.description,'endpoint_ref',s.endpoint_ref,'pricing_mode',s.pricing_mode,
    'lifecycle',s.lifecycle,'provider_healthy',s.provider_healthy,'purchasable',s.lifecycle='published' and s.provider_healthy,
    'can_manage',billing.tenant_can_manage(s.owner_tenant_ref,p_tenants),
    'interfaces',s.interfaces,'interface_source',s.interface_source,
    'price',case when p.id is null then null else jsonb_build_object('id',p.id,'version',p.version,
      'currency',p.currency,'fixed_amount_minor',p.fixed_amount_minor,'effective_at',p.effective_at,
      'components',coalesce((select jsonb_agg(to_jsonb(c) - 'price_version_id' order by c.meter_code)
        from billing.price_components c where c.price_version_id=p.id),'[]'::jsonb)) end)
    order by s.service_kind,s.service_ref),'[]'::jsonb))
  from billing.services s left join current_prices p on p.service_ref=s.service_ref
  where s.lifecycle<>'retired' or billing.tenant_can_manage(s.owner_tenant_ref,p_tenants)
$$;

notify pgrst,'reload schema';
commit;
