-- Private operator evidence only. No journal writes and no historical ownership inference.
begin;
set local role re8ch_billing_owner;
set local lock_timeout='3s';
create table native_ledger.namespace_evidence (
 namespace text primary key, uid uuid not null, tenant_ref text not null,
 confirmed_from timestamptz not null, confirmed_at timestamptz not null,
 allocation jsonb, check(confirmed_at>=confirmed_from)
);
create table native_ledger.cost_coverage (
 cluster text primary key, sampled_at timestamptz not null, report jsonb not null
);
revoke all on native_ledger.namespace_evidence,native_ledger.cost_coverage
 from public,anon,authenticated,service_role,payment_app_ro,payment_app_rw,dbrole_readonly,dbrole_offline,dbrole_admin;
reset role;
create index if not exists resource_observed_brin on bifurcate_metering.resource_quota_observations using brin(observed_at);
set local role re8ch_billing_owner;
create or replace function payment_api.bifurcate_resource_quotas(p_tenants text[])
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
with owners as materialized (
 select * from native_ledger.namespace_evidence
 where tenant_ref=any(p_tenants) and confirmed_at between now()-interval '5 minutes' and now()
), latest as (
 select distinct on (assigned,resource_ref,meter) * from (
 select q.*,q.tenant_ref assigned from bifurcate_metering.resource_quota_observations q
 where q.tenant_ref=any(p_tenants)
 union all
 select q.*,o.tenant_ref assigned from bifurcate_metering.resource_quota_observations q
 join owners o on split_part(q.resource_ref,'/',5)=o.namespace
 where q.tenant_ref is null and q.source_ref='platform-bifurcate'
  and q.resource_ref like 'k8s://re8ch/namespaces/%/resourcequotas/%'
  and q.observed_at>=now()-interval '10 minutes'
  and q.observed_at between o.confirmed_from and o.confirmed_at
 ) x order by assigned,resource_ref,meter,observed_at desc,event_id desc
)
select jsonb_build_object(
 'items',coalesce((select jsonb_agg((to_jsonb(l)-'assigned')||jsonb_build_object(
   'tenant_ref',assigned,'accounting_posted',false) order by assigned,resource_ref,meter) from latest l),'[]'),
 'allocations',coalesce((select jsonb_agg(jsonb_build_object('namespace',namespace,
   'tenant_ref',tenant_ref,'observed_at',confirmed_at,'opencost',allocation)
   order by tenant_ref,namespace) from owners),'[]'))
$$;
commit;
