begin transaction isolation level serializable;

do $$
declare v_price uuid;
begin
  if not exists(select 1 from billing.services where service_ref='platform/application.ledger.v1'
    and lifecycle='published' and provider_healthy and pricing_mode='metered') then
    raise exception 'Ledger Catalog service is not published and healthy';
  end if;
  select id into v_price from billing.price_versions
    where service_ref='platform/application.ledger.v1' and source_ref='catalog:ledger:v1';
  if not exists(select 1 from billing.price_components where price_version_id=v_price
    and meter_code='instance_runtime' and display_unit='instance-hour' and bundle_quantity=3600) then
    raise exception 'Ledger instance runtime meter is missing';
  end if;
  if not exists(select 1 from billing.service_resources where
    service_ref='platform/application.ledger.v1' and provider_kind='bifurcate'
    and resource_class='application.ledger.v1' and healthy) then
    raise exception 'Ledger Bifurcate resource is not healthy';
  end if;
end $$;

rollback;
