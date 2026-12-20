-- Stage immutable Catalog prices before activation. Never create a usage event or debit here.
begin transaction isolation level serializable;
set local lock_timeout='3s';
set local role re8ch_billing_owner;
do $$
declare
  item record;
  source text;
  rate record;
begin
  select credits_numerator,minor_denominator into strict rate from billing.purchase_rates
   where currency='CNY' and effective_at<=now() order by effective_at desc limit 1;
  if rate.credits_numerator<>rate.minor_denominator or rate.credits_numerator<=0 then
    raise exception 'one minor unit must equal one Credit';
  end if;
  for item in select * from (values ('8iops/agent-runtime.v1','/v1/agents'),('8iops/tool-catalog.v1','/v1/catalog')) s(ref,path)
  loop
    source:='catalog/'||item.ref||'/successful-call-v1';
    perform 1 from billing.services where service_ref=item.ref and owner_tenant_ref='8iops'
      and endpoint_ref='https://eighti.service.re8ch.com'||item.path and pricing_mode='metered'
      and service_kind='software' and lifecycle<>'retired' for update;
    if not found then raise exception 'missing 8iops service %',item.ref; end if;
    if not exists(select from billing.price_versions where service_ref=item.ref) then
      with price as (
        insert into billing.price_versions(service_ref,source_ref) values(item.ref,source) returning id
      )
      insert into billing.price_components(price_version_id,meter_code,display_unit,bundle_quantity,amount_minor)
        select id,'successful_calls','call',1,1 from price;
    end if;
    if (select count(*) from billing.price_versions where service_ref=item.ref)<>1 or not exists(
      select from billing.price_versions v join billing.price_components c on c.price_version_id=v.id
      where v.service_ref=item.ref and v.source_ref=source and v.fixed_amount_minor is null
        and v.currency='CNY' and v.effective_at<=now() and c.meter_code='successful_calls'
        and c.display_unit='call' and c.bundle_quantity=1 and c.amount_minor=1
        and (select count(*) from billing.price_components where price_version_id=v.id)=1
    ) then raise exception '8iops tariff conflict for %',item.ref; end if;
  end loop;
end $$;
commit;
