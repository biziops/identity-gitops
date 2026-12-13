begin;
-- Management allocations never post customer wallet movements.
create table bifurcate_metering.service_cost_days (
 source_ref text not null references bifurcate_metering.occupancy_sources,
 starts timestamptz not null, report jsonb not null,
 primary key(source_ref,starts),
 check (report ?& array['hours','basis','evidence','services'] and (report->>'hours')::int between 1 and 24 and report->>'basis'='contract-v1'
        and report->>'evidence' ~ '^[0-9a-f]{64}$' and jsonb_typeof(report->'services')='object'),
 exclude using gist (tsrange(starts at time zone 'UTC',
  (starts at time zone 'UTC')+((report->>'hours')::int)*interval '1 hour','[)') with &&)
);
alter table bifurcate_metering.service_cost_days owner to re8ch_billing_owner;
revoke all on bifurcate_metering.service_cost_days from public,anon,authenticated,service_role,payment_app_ro,payment_app_rw,dbrole_readonly,dbrole_offline,dbrole_admin;

create function bifurcate_metering.bind_cost_owners() returns trigger language plpgsql
set search_path=pg_catalog,pg_temp as $$
begin
 new.report := new.report || jsonb_build_object('owners',(
   select jsonb_object_agg(service_ref,owner_tenant_ref) from billing.services
   where lifecycle='published' and (new.report->'services') ? service_ref));
 return new;
end $$;
create trigger bind_cost_owners before insert on bifurcate_metering.service_cost_days
for each row execute function bifurcate_metering.bind_cost_owners();

-- Resolve each actual provider leg once. Refunds use their own posting date.
create view bifurcate_metering.service_postings as
with models as (
 select a.owner_ref org,a.unit,m.id,
 case when m.meter like 'catalog.%' then m.name else 'app:'||m.id end ref
 from billing.accounts a join bifurcate_metering.models m on m.owner_account=a.id
 where a.owner_kind='organization' and (m.meter like 'app.%' or m.meter like 'catalog.%')
), sales as (
 select t.org,t.ref,t.unit,m.id from models t
 join bifurcate_metering.quotas q on q.model_id=t.id
 join bifurcate_metering.measurements m on m.quota_id=q.id where m.state='settled'
)
select s.org,s.ref,s.unit,coalesce(p.created_at,f.created_at) posted,
 coalesce(p.amount,0)+coalesce(f.amount,0) gross,coalesce(f.amount,0) fee,0::bigint refund
 from sales s
 left join billing.gnc_transfer_refs p on p.source_ref='measurement:'||s.id||':provider'
 left join billing.gnc_transfer_refs f on f.source_ref='measurement:'||s.id||':platform'
union all
select s.org,s.ref,s.unit,coalesce(p.created_at,f.created_at),0,-coalesce(f.amount,0),coalesce(p.amount,0)+coalesce(f.amount,0)
 from sales s join bifurcate_metering.refunds r on r.measurement_id=s.id
 left join billing.gnc_transfer_refs p on p.transfer_id=r.provider_transfer
 left join billing.gnc_transfer_refs f on f.transfer_id=r.platform_transfer
union all
select a.owner_ref,coalesce(q.service_ref,u.service_ref),a.unit,p.created_at,p.amount+coalesce(f.amount,0),coalesce(f.amount,0),0
 from billing.revenue_allocations r join billing.accounts a on a.id=r.account_id and a.owner_kind='organization'
 join billing.gnc_transfer_refs p on p.transfer_id=r.transfer_id
 left join billing.gnc_transfer_refs f on f.source_ref=r.source_ref||':platform'
 left join billing.quote_items q on r.source_ref='quote-settle:'||q.quote_id||':'||q.ordinal
 left join billing.usage_ratings u on r.source_ref='usage:'||u.event_id
 where r.recipient_kind='provider' and r.status='settled' and r.tenant_ref=a.owner_ref;
alter view bifurcate_metering.service_postings owner to re8ch_billing_owner;
revoke all on bifurcate_metering.service_postings from public,anon,authenticated,service_role,payment_app_ro,payment_app_rw,dbrole_readonly,dbrole_offline,dbrole_admin;

-- Keep the existing register private and reuse its server-authorized service inventory.
alter function payment_api.billing_wallets(uuid,text[]) set schema bifurcate_metering;
revoke all on function bifurcate_metering.billing_wallets(uuid,text[]) from public,payment_app_ro;
create function payment_api.billing_wallets(p_actor uuid,p_tenants text[])
returns jsonb language sql stable security definer set jit=off set search_path=pg_catalog,pg_temp as $$
with base as materialized (select bifurcate_metering.billing_wallets(p_actor,p_tenants) doc),
windows as (
 select starts,starts+(report->>'hours')::int*interval '1 hour' ends,report
 from bifurcate_metering.service_cost_days order by starts desc limit 31
), scope as (
 select distinct s->>'org' org,s->>'ref' ref from base,jsonb_array_elements(doc->'services') s
), accounts as (
 select id,owner_ref org,unit from billing.accounts where owner_kind='organization' and owner_ref=any(p_tenants)
), legs as (
 select a.org,a.unit,a.id ledger,'available' kind from accounts a
 union all select a.org,a.unit,q.escrow_account,'reserved' from accounts a join bifurcate_metering.quotas q on q.consumer_account=a.id
), movements as (
 select a.org,a.unit,a.kind,t.post_date at time zone 'UTC' stamp,u.minor_scale,
 -(s.quantity_num::numeric*(power(10,u.minor_scale)::bigint/s.quantity_denom)) delta
 from legs a join billing.credit_units u on u.unit=a.unit
 join billing.gnc_accounts g on g.billing_account_id=a.ledger
 join gnucash.splits s on s.account_guid=g.account_guid
 join gnucash.transactions t on t.guid=s.tx_guid
), balances as (
 select w.starts,m.org,m.unit,m.minor_scale,coalesce(sum(delta) filter(where stamp<w.starts),0) opening,
 coalesce(sum(delta) filter(where kind='available'),0) available,
 coalesce(sum(delta) filter(where kind='reserved'),0) reserved,
 coalesce(sum(delta) filter(where stamp>=w.starts),0) change
 from windows w join movements m on m.stamp<w.ends group by 1,2,3,4
), cash as (
 select w.starts,a.org,e.currency,
 coalesce(sum(case when e.direction='in' then e.amount_minor else -e.amount_minor end) filter(where recorded_at<w.starts),0) opening,
 coalesce(sum(e.amount_minor) filter(where recorded_at>=w.starts and direction='in'),0) receipts,
 coalesce(sum(e.amount_minor) filter(where recorded_at>=w.starts and direction='out'),0) payments
 from windows w join billing.pool_cash_evidence e on e.recorded_at<w.ends
 join billing.funds_pools p on p.id=e.pool_id join accounts a on a.id=p.owner_account_id
 group by 1,2,3
), service_rows as (
 select w.starts,w.ends,s.org,s.ref,case when w.report->'owners'->>s.ref=s.org then w.report->'services'->s.ref end cost,
 (select count(*) from billing.usage_events u where u.service_ref=s.ref and u.settled_at is null
    and u.period_end>=w.starts and u.period_end<w.ends) pending,
 coalesce(sum(gross),0) gross,coalesce(sum(fee),0) fee,coalesce(sum(refund),0) refunds,
 bool_or(p.unit<>'CREDITS') other
 from windows w cross join scope s left join bifurcate_metering.service_postings p
 on p.org=s.org and p.ref=s.ref and p.posted>=w.starts and p.posted<w.ends
 group by w.starts,w.ends,s.org,s.ref,w.report
), priced as (
 select r.*,case when other is not true then
 (select minor_denominator::numeric/(100*credits_numerator) from billing.purchase_rates
  where currency='CNY' and effective_at<=r.starts order by effective_at desc limit 1) end rate,
 (select sum(value::numeric) from jsonb_each_text(cost->'amounts')) expense
 from service_rows r
)
select doc||jsonb_build_object('periods',coalesce((select jsonb_agg(jsonb_build_object(
 'start',w.starts,'end',w.ends,
 'services',coalesce((select jsonb_agg(jsonb_build_object(
 'org',p.org,'ref',p.ref,'rate',rate::text,'gross',(gross*rate)::text,'refunds',(refunds*rate)::text,
 'fees',(fee*rate)::text,'cost',cost,'pending',pending,
 'profit',((gross-refunds-fee)*rate-expense)::text)) from priced p where p.starts=w.starts),'[]'),
 'balances',coalesce((select jsonb_agg(jsonb_build_object('org',org,'unit',unit,'scale',minor_scale,
 'opening',opening::text,'available',available::text,'reserved',reserved::text,'change',change::text,
 'closing',(available+reserved)::text)) from balances b where b.starts=w.starts),'[]'),
 'cash',coalesce((select jsonb_agg(jsonb_build_object('org',org,'currency',currency,'opening',opening::text,
 'receipts',receipts::text,'payments',payments::text,'closing',(opening+receipts-payments)::text))
 from cash c where c.starts=w.starts),'[]')
 ) order by starts desc) from windows w),'[]')) from base
$$;
alter function payment_api.billing_wallets(uuid,text[]) owner to re8ch_billing_owner;
revoke all on function payment_api.billing_wallets(uuid,text[]) from public,anon,authenticated,service_role,payment_app_rw;
grant execute on function payment_api.billing_wallets(uuid,text[]) to payment_app_ro;
notify pgrst,'reload schema';
commit;
