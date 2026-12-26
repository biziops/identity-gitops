-- Separate supplier step after verified publication. Never provision a consumer quota here.
begin transaction isolation level serializable;
set local lock_timeout='3s';
set local role re8ch_billing_owner;
do $$
declare
  ref constant text := 'siren-observer/observability.v1';
  wallet uuid;
begin
  select a.id into strict wallet from billing.accounts a join billing.services s
    on a.owner_ref=s.owner_tenant_ref
  where a.owner_kind='organization' and a.unit='CREDITS' and s.owner_tenant_ref='siren-observer'
    and s.service_ref=ref and s.endpoint_ref='https://siren.service.re8ch.com'
    and s.service_kind='software' and s.lifecycle='published' and s.pricing_mode='metered'
    and s.provider_healthy and exists(select from billing.service_resources r
      where r.service_ref=ref and r.healthy and r.verified_at is not null);
  insert into bifurcate_metering.models(owner_account,name,revision,meter,measurement_unit,
    bundle_quantity,price_atoms,public)
  values(wallet,ref,'v1','catalog.siren.request','successful request',1,1,true)
  on conflict(owner_account,name,revision) do nothing;
  if not exists(select from bifurcate_metering.models where owner_account=wallet and name=ref
    and revision='v1' and meter='catalog.siren.request' and measurement_unit='successful request'
    and bundle_quantity=1 and price_atoms=1 and public and active) then
    raise exception 'Siren tariff conflict';
  end if;
end $$;
commit;
