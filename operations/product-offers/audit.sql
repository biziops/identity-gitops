-- Include services omitted by service_catalog_list when price or health is missing.
with current_prices as (
  select distinct on (service_ref) *
  from billing.price_versions where effective_at <= now()
  order by service_ref, effective_at desc
)
select s.owner_tenant_ref, s.service_ref, s.lifecycle, s.pricing_mode,
       p.version, p.currency, p.fixed_amount_minor, p.source_ref, p.effective_at,
       c.meter_code, c.display_unit, c.bundle_quantity, c.amount_minor,
       case
         when p.id is null then 'missing_current_price'
         when nullif(trim(p.source_ref),'') is null then 'missing_source'
         when (s.pricing_mode in ('fixed','fixed_and_metered')) <> (p.fixed_amount_minor is not null)
           or (s.pricing_mode in ('metered','fixed_and_metered')) <> (c.meter_code is not null)
           then 'mode_mismatch'
         when c.meter_code is not null and trim(c.display_unit)='' then 'missing_unit'
         else 'ok'
       end as price_status
from billing.services s
left join current_prices p using(service_ref)
left join billing.price_components c on c.price_version_id=p.id
where s.lifecycle <> 'retired'
order by s.owner_tenant_ref, s.service_ref, c.meter_code;
