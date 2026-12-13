begin;
-- Per-owner register. No counterparty account, raw source, memo or request key leaves PG.
create or replace function payment_api.billing_wallets(p_actor uuid,p_tenants text[])
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
with owned as materialized (
 select a.id,a.owner_kind,a.owner_ref,a.unit,u.minor_scale
 from billing.accounts a join billing.credit_units u using(unit)
 where billing.can_use(a.id,p_actor,p_tenants)
), books as (
 select id wallet,id ledger,minor_scale,'available' section from owned where owner_kind='personal'
 union all
 select a.id,q.escrow_account,a.minor_scale,'reserved'
 from owned a join bifurcate_metering.quotas q on q.consumer_account=a.id where a.owner_kind='personal'
), register as (
 select a.wallet,a.section,t.guid, t.post_date at time zone 'UTC' posted, r.kind,
   -(s.quantity_num::numeric*(power(10,a.minor_scale)::bigint/s.quantity_denom))::bigint delta
 from books a join billing.gnc_accounts g on g.billing_account_id=a.ledger
 join gnucash.splits s on s.account_guid=g.account_guid
 join gnucash.transactions t on t.guid=s.tx_guid
 left join billing.gnc_transfer_refs r on r.transaction_guid=t.guid
), lines as (
 select *,sum(delta) over(partition by wallet,section order by posted,guid rows unbounded preceding) running
 from register
), recent as (
 select * from lines order by posted desc,guid desc,section limit 3000
), services as (
 select s.owner_tenant_ref org,s.service_ref ref,s.name,s.service_kind category,s.provider_healthy healthy
 from billing.services s where s.lifecycle='published' and s.owner_tenant_ref=any(p_tenants)
 union all
 select distinct a.owner_ref,'app:'||m.id,m.name,'app',null::boolean
 from owned a join bifurcate_metering.models m on m.owner_account=a.id
 where a.owner_kind='organization' and m.public and m.active and m.meter like 'app.%'
), tariffs as (
 select a.owner_ref org,a.unit,a.minor_scale,m.id,case when m.meter like 'catalog.%' then m.name else 'app:'||m.id end ref
 from owned a join bifurcate_metering.models m on m.owner_account=a.id
 where a.owner_kind='organization' and (m.meter like 'catalog.%' or m.meter like 'app.%')
), events as (
 select t.org,t.ref,t.unit,t.minor_scale,m.id,
   coalesce(p.amount,0) provider,coalesce(f.amount,0) fee
 from tariffs t join bifurcate_metering.quotas q on q.model_id=t.id
 join bifurcate_metering.measurements m on m.quota_id=q.id and m.state='settled'
 left join billing.gnc_transfer_refs p on p.source_ref='measurement:'||m.id||':provider'
 left join billing.gnc_transfer_refs f on f.source_ref='measurement:'||m.id||':platform'
), flows as (
 select e.org,e.ref,e.unit,e.minor_scale,e.provider+e.fee gross,e.fee,
        coalesce(rev.total,0) refunds,coalesce(rev.fee,0) fee_return
 from events e left join lateral (
  select sum(coalesce(p.amount,0)+coalesce(f.amount,0)) total,sum(f.amount) fee
  from bifurcate_metering.refunds r
  left join billing.gnc_transfer_refs p on p.transfer_id=r.provider_transfer
  left join billing.gnc_transfer_refs f on f.transfer_id=r.platform_transfer
  where r.measurement_id=e.id
 ) rev on true
 union all
 select a.owner_ref,coalesce(q.service_ref,u.service_ref),a.unit,a.minor_scale,
        p.amount+coalesce(f.amount,0),coalesce(f.amount,0),0,0
 from billing.revenue_allocations r join owned a on a.id=r.account_id and a.owner_kind='organization'
 join billing.gnc_transfer_refs p on p.transfer_id=r.transfer_id
 left join billing.gnc_transfer_refs f on f.source_ref=r.source_ref||':platform'
 left join billing.quote_items q on r.source_ref='quote-settle:'||q.quote_id||':'||q.ordinal
 left join billing.usage_ratings u on r.source_ref='usage:'||u.event_id
 where r.recipient_kind='provider' and r.status='settled' and r.tenant_ref=a.owner_ref
), totals as (
 select org,ref,unit,minor_scale,sum(gross) gross,sum(fee-fee_return) fees,sum(refunds) refunds,
 sum(gross-refunds-fee+fee_return) net,count(*) postings
 from flows group by 1,2,3,4
)
select jsonb_build_object(
 'asOf',statement_timestamp(),'book','bifurcate-software@0.1.0',
 'wallets',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'ownerKind',a.owner_kind,'ownerRef',a.owner_ref,
 'unit',unit,'scale',minor_scale,'reserved',(select coalesce(sum(billing.gnc_balance(b.ledger)),0)::text from books b where b.wallet=a.id and b.section='reserved'),'balance',billing.gnc_balance(a.id),'atoms',billing.gnc_balance(a.id)::text)
 order by unit,a.id) from owned a),'[]'),
 'journalCount',(select count(*) from lines),
 'journal',coalesce((select jsonb_agg(jsonb_build_object('wallet',wallet,'section',section,'transaction',guid,'posted',posted,
 'kind',coalesce(kind,'posting'),'delta',delta::text,'balance',running::text) order by posted desc,guid desc,section) from recent),'[]'),
 'services',coalesce((select jsonb_agg(jsonb_build_object('org',s.org,'ref',s.ref,'name',s.name,'category',s.category,
 'healthy',s.healthy,'statements',coalesce((select jsonb_agg(jsonb_build_object('unit',unit,'scale',minor_scale,
 '4110',gross::text,'4910',refunds::text,'fee',fees::text,'net',net::text,'postings',postings) order by unit)
 from totals x where x.org=s.org and x.ref=s.ref),'[]')) order by s.org,s.name,s.ref) from services s),'[]'))
$$;
revoke all on function payment_api.billing_wallets(uuid,text[]) from public,anon,authenticated,service_role;
grant execute on function payment_api.billing_wallets(uuid,text[]) to payment_app_ro;
notify pgrst,'reload schema';
commit;
