-- Scope transfers to their endpoints. Resource root conveys no wallet rights.
with legs as (
 select a.owner_ref payer,b.owner_ref payee,r.kind,r.amount,r.created_at stamp
 from billing.gnc_transfer_refs r
 join billing.accounts a on a.id=r.debit_billing_account_id
 join billing.accounts b on b.id=r.credit_billing_account_id
 where a.owner_kind='organization' and b.owner_kind='organization'
 and a.unit='CREDITS' and b.unit='CREDITS'
 union all
 select a.owner_ref,b.owner_ref,'metered',
        m.provider_atoms-m.refunded_atoms+m.refunded_platform_atoms,m.settled_at
 from bifurcate_metering.measurements m
 join bifurcate_metering.quotas q on q.id=m.quota_id
 join bifurcate_metering.models model on model.id=q.model_id
 join billing.accounts a on a.id=q.consumer_account
 join billing.accounts b on b.id=model.owner_account
 where a.owner_kind='organization' and b.owner_kind='organization'
 and a.unit='CREDITS' and b.unit='CREDITS' and m.state='settled'
), edges as (
 select payer,payee,kind,sum(amount)::text atoms,count(*) records,max(stamp) latest
 from legs where payer<>payee and (payer=any(p_tenants) or payee=any(p_tenants))
 group by payer,payee,kind
), contracts as (
 select distinct s.consumer_tenant_ref payer,v.owner_tenant_ref payee,v.service_ref service
 from billing.subscriptions s join billing.services v using(service_ref)
 where (s.consumer_tenant_ref=any(p_tenants) or v.owner_tenant_ref=any(p_tenants))
 and s.status='active' and s.starts_at<=now() and (s.ends_at is null or s.ends_at>now())
), deps as (
 select s.owner_tenant_ref org,d.service_ref service,d.relationship,d.dependency_service_ref target,t.owner_tenant_ref provider
 from billing.service_dependencies d join billing.services s using(service_ref)
 join billing.services t on t.service_ref=d.dependency_service_ref
 where s.owner_tenant_ref=any(p_tenants)
), outstanding as (
 select v.owner_tenant_ref org,v.service_ref service,count(*) pending
 from billing.usage_events u join billing.services v using(service_ref)
 where u.settled_at is null and v.owner_tenant_ref=any(p_tenants)
 group by 1,2
)
select jsonb_build_object(
 'transfers',coalesce((select jsonb_agg(e order by latest desc) from edges e),'[]'),
 'contracts',coalesce((select jsonb_agg(c order by service) from contracts c),'[]'),
 'dependencies',coalesce((select jsonb_agg(d order by service,target) from deps d),'[]'),
 'outstanding',coalesce((select jsonb_agg(o order by service) from outstanding o),'[]'))
