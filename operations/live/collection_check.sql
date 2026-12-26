begin isolation level serializable;
set local statement_timeout='15s';
do $$
declare x bifurcate_metering.resource_quota_observations; y bifurcate_metering.occupancy_observations; r jsonb;
begin
 select * into strict x from bifurcate_metering.resource_quota_observations where observed_at>now()-interval '10 minutes' limit 1;
 x.event_id:='hc-'||gen_random_uuid();
 for i in 1..2 loop
  r:=payment_api.bifurcate_resource_observe(x.event_id,x.tenant_ref,x.resource_ref,x.meter,x.measurement_unit,x.capacity,x.used,x.observed_at,x.evidence_sha256,x.source_ref);
  if r->>'accounting_posted' is distinct from 'false' or r->>'event_id' is distinct from x.event_id then raise exception 'unexpected posting';end if;
 end loop;
 begin
  perform payment_api.bifurcate_resource_observe(x.event_id,x.tenant_ref,x.resource_ref,x.meter,x.measurement_unit,x.capacity,x.used+1,x.observed_at,x.evidence_sha256,x.source_ref);
  raise exception 'accepted different data';
 exception when unique_violation then null;
 end;
 select * into strict y from bifurcate_metering.occupancy_observations order by received_at desc limit 1;
 r:=payment_api.bifurcate_occupancy_observe(jsonb_build_array(y.evidence),y.source_ref);
 if r->'accepted' is distinct from jsonb_build_array(y.event_id) then raise exception 'missing receipt';end if;
end$$;
select 'resource-write-retry-conflict-occupancy-replay-pass';
rollback;
