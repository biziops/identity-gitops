begin;
-- A provider observation is not a customer's authorization to consume Credits.
create table bifurcate_metering.occupancy_sources (
 source_ref text primary key, tenant_ref text not null
);
create table bifurcate_metering.occupancy_observations (
 event_id text primary key, source_ref text not null references bifurcate_metering.occupancy_sources,
 tenant_ref text not null, resource_ref text not null, meter text not null, measurement_unit text not null,
 period_start timestamptz not null, period_end timestamptz not null, quantity numeric not null check(quantity>=0),
 evidence jsonb not null, received_at timestamptz not null default now(),
 unique(tenant_ref,resource_ref,meter,period_start,period_end)
);
create function payment_api.bifurcate_occupancy_observe(p_events jsonb,p_source text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare
 t text; e jsonb; k text; r text; m text; u text; s timestamptz; f timestamptz; q numeric; g numeric;
 original jsonb; ids text[] := '{}'; canonical text;
begin
 select tenant_ref into strict t from bifurcate_metering.occupancy_sources where source_ref=p_source;
 if jsonb_typeof(p_events) is distinct from 'array' or jsonb_array_length(p_events) not between 1 and 100
 then raise exception 'invalid batch' using errcode='22023'; end if;
 for e in select value from jsonb_array_elements(p_events) order by value->>'eventId' loop
   k:=e->>'eventId'; r:=e->>'resourceRef'; m:=e->>'meter'; u:=e->>'unit';
   s:=(e->>'periodStart')::timestamptz; f:=(e->>'periodEnd')::timestamptz;
   q:=(e->>'quantity')::numeric; g:=(e#>>'{dimensions,gauge}')::numeric;
   canonical:=format('["%s","%s","compute","%s",%s,%s]',t,r,m,extract(epoch from s)::bigint,extract(epoch from f)::bigint);
   if (e->>'tenantRef'=t and r ~ '^[A-Za-z0-9_:/.-]{1,255}$'
       and m ~ '^occupancy[.]tenant-((namespace|claim)-(cpu|memory)-request|workload-(cpu|memory)-used)$'
       and u=case when m like '%-cpu-%' then 'core-second' else 'GiB-second' end
       and e->>'serviceClass'='compute.workload.v1' and e->>'schemaVersion'='usage.re8ch.com/v1'
       and e->>'sourceOperationId'='birfucate:'||substr(k,4)
       and k='ue_'||left(encode(sha256(convert_to(canonical,'UTF8')),'hex'),32)
       and e->'pricingApplied'='false'::jsonb and e->'accountingPosted'='false'::jsonb
       and jsonb_typeof(e->'quantity')='number' and jsonb_typeof(e#>'{dimensions,gauge}')='number'
       and q>=0 and g>=0 and f>s and f<=now()+interval '5 minutes'
       and date_trunc('second',s)=s and date_trunc('second',f)=f and (e->>'observedAt')::timestamptz=f
       and (e#>>'{dimensions,durationSeconds}')::numeric=extract(epoch from f-s)
       and abs(q-g*extract(epoch from f-s))<=greatest(q,1)*1e-12
       and not k=any(ids)) is not true then
      raise exception 'invalid occupancy evidence' using errcode='22023';
   end if;
   insert into bifurcate_metering.occupancy_observations
     (event_id,source_ref,tenant_ref,resource_ref,meter,measurement_unit,period_start,period_end,quantity,evidence)
     values(k,p_source,t,r,m,u,s,f,q,e) on conflict (event_id) do nothing;
   if not found then
     select evidence into original from bifurcate_metering.occupancy_observations where event_id=k and source_ref=p_source;
     if original is distinct from e then raise exception 'conflicting evidence' using errcode='23505'; end if;
   end if;
   ids:=array_append(ids,k);
 end loop;
 return jsonb_build_object('accepted',ids);
end $$;
-- Retain complete source windows. Never sum namespace and claim requests or requests and actual usage.
create view bifurcate_metering.occupancy_reconciliation as
with windows as (
 select o.*, max(period_end) over (partition by tenant_ref,resource_ref,meter
    order by period_start,period_end,event_id rows between unbounded preceding and 1 preceding) prior_end
 from bifurcate_metering.occupancy_observations o
)
select event_id,tenant_ref,resource_ref,meter,measurement_unit,period_start,period_end,quantity,
 case when prior_end>period_start then 'overlap_review'
      when meter like '%-used' then 'workload_usage'
      when meter like '%-claim-%' then 'claim_request' else 'namespace_request' end classification,
 greatest(0,extract(epoch from least(period_end,coalesce(prior_end,period_start))-period_start)) overlap_seconds,
 false as billable
from windows;
alter table bifurcate_metering.occupancy_sources owner to re8ch_billing_owner;
alter table bifurcate_metering.occupancy_observations owner to re8ch_billing_owner;
alter view bifurcate_metering.occupancy_reconciliation owner to re8ch_billing_owner;
alter function payment_api.bifurcate_occupancy_observe(jsonb,text) owner to re8ch_billing_owner;
revoke all on bifurcate_metering.occupancy_sources,bifurcate_metering.occupancy_observations,bifurcate_metering.occupancy_reconciliation from public,dbrole_readonly,dbrole_offline,dbrole_admin,payment_app_ro,payment_app_rw;
revoke all on function payment_api.bifurcate_occupancy_observe(jsonb,text) from public,dbrole_readonly,dbrole_offline,dbrole_admin,payment_app_ro;
grant execute on function payment_api.bifurcate_occupancy_observe(jsonb,text) to payment_app_rw;
notify pgrst,'reload schema';
commit;
