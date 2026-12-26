-- Run alongside audit.sql with supplier read access. Keep each settlement
-- rail separate. A model or a wallet definition does not open checkout.
with terms as (
 select 'model' rail, m.name service, m.revision, m.meter, m.measurement_unit unit,
        m.bundle_quantity quantity, a.unit currency, m.price_atoms::numeric amount_minor,
        u.minor_scale scale, null::text provider, null::numeric included,
        null::numeric cap_minor
 from bifurcate_metering.models m
 join billing.accounts a on a.id=m.owner_account
 join billing.credit_units u on u.unit=a.unit
 where m.active and m.public
 union all
 select 'wallet',service_ref,plan,meter,
        case meter when 'instance_runtime' then 'second' when 'successful_calls' then 'call' end,
        units_per_cent,'USD',1,2,null,null,null
 from payment.product_plans
 union all
 select 'subscription',service,plan,null,'month',period_months,currency,amount_minor,2,
        provider,null,null
 from payment.software_contract_offers where currency='USD'
 union all
 select distinct 'usage',m.name,t.revision,m.meter,m.measurement_unit,
        m.bundle_quantity,'USD',t.bundle_minor,2,t.provider,t.included,t.ceiling_minor
 from bifurcate_metering.software_usage_terms t
 join bifurcate_metering.models m on m.id=t.model_id
 where t.environment='production' and t.revoked_at is null
   and m.meter='software.siren.request'
)
select * from terms order by rail,service,revision,provider;
