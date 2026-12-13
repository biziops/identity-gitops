begin;
-- Retain only the last confirmed boundary per stream. No runtime dependency on a retired receiver.
create table bifurcate_metering.occupancy_cutover (
 tenant_ref text not null, resource_ref text not null, meter text not null,
 closed_until timestamptz not null, primary key (tenant_ref,resource_ref,meter)
);
alter table bifurcate_metering.occupancy_cutover owner to re8ch_billing_owner;
revoke all on bifurcate_metering.occupancy_cutover from public,dbrole_readonly,dbrole_offline,dbrole_admin,payment_app_ro,payment_app_rw;
create or replace view bifurcate_metering.occupancy_reconciliation as
with windows as (
 select o.*, greatest(c.closed_until, max(period_end) over (partition by tenant_ref,resource_ref,meter
    order by period_start,period_end,event_id rows between unbounded preceding and 1 preceding)) prior_end
 from bifurcate_metering.occupancy_observations o
 left join bifurcate_metering.occupancy_cutover c using (tenant_ref,resource_ref,meter)
)
select event_id,tenant_ref,resource_ref,meter,measurement_unit,period_start,period_end,quantity,
 case when prior_end>period_start then 'overlap_review'
      when meter like '%-used' then 'workload_usage'
      when meter like '%-claim-%' then 'claim_request' else 'namespace_request' end classification,
 greatest(0,extract(epoch from least(period_end,coalesce(prior_end,period_start))-period_start)) overlap_seconds,
 false as billable
from windows;
commit;
