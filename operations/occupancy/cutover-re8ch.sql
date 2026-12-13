-- One-time import after receipt audit. Never import amounts from the former receiver.
begin;
with streams as (
 select tenant_ref,resource_ref,meter,min(period_end) first_end
 from bifurcate_metering.occupancy_observations
 where tenant_ref='re8ch' and source_ref='platform-bifurcate'
 group by tenant_ref,resource_ref,meter
)
insert into bifurcate_metering.occupancy_cutover(tenant_ref,resource_ref,meter,closed_until)
select s.tenant_ref,s.resource_ref,s.meter,max((r.event_json::jsonb->>'periodEnd')::timestamptz)
from streams s join tenant_runtime.received_usage r
 on r.tenant_ref=s.tenant_ref and r.resource_ref=s.resource_ref
 and r.event_json::jsonb->>'meter'=s.meter
where (r.event_json::jsonb->>'periodEnd')::timestamptz<=s.first_end
group by s.tenant_ref,s.resource_ref,s.meter on conflict do nothing;
commit;
