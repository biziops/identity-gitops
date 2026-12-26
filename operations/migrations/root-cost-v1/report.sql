-- Management cost already included in service P&L. Never add this to expenses twice.
with costs as (
 select d.starts,d.source_ref,(report->>'hours')::int hours,
   report->>'evidence' evidence,encode(sha256(convert_to(report::text,'UTF8')),'hex') digest,
   s.ref,s.details->'gaps' gaps,
   (select sum(value::numeric) from jsonb_each_text(s.details->'amounts')) cny,
   (select 100*credits_numerator::numeric/minor_denominator from billing.purchase_rates
     where currency='CNY' and effective_at<=d.starts order by effective_at desc limit 1) rate
 from bifurcate_metering.service_cost_days d
 join bifurcate_metering.occupancy_sources o using(source_ref)
 cross join lateral jsonb_each(report->'services') s(ref,details)
 where d.source_ref='platform-bifurcate' and o.tenant_ref='re8ch'
 and report->>'basis'='contract-v1' and report->'owners'->>s.ref='re8ch'
 and s.ref like 'platform/%' and s.ref<>'platform/application.ledger.v1'
)
select starts at time zone 'Asia/Shanghai' start_shanghai,hours,ref,cny,rate,
 cny*rate exact_credits,gaps,evidence,digest
from costs order by starts,ref;
