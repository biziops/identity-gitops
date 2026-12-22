begin;
-- Empty until a reviewed provider account is provisioned in pg-billing.
create table bifurcate_metering.siren_merchants (
 provider text not null check(provider in ('stripe','paypal')),
 merchant text not null check(btrim(merchant)<>''),
 enabled boolean not null default false,
 primary key(provider,merchant)
);

-- Never promote legacy sandbox consents. The existing immutability trigger
-- covers every new column. Only the private importer can create terms.
alter table bifurcate_metering.software_usage_terms
 add column environment text not null default 'sandbox',
 add column signed_contract text check(btrim(signed_contract)<>''),
 add column provider_customer text check(btrim(provider_customer)<>''),
 add constraint siren_consent_scope check(
   (environment='sandbox' and signed_contract is null and provider_customer is null)
   or (environment='production' and signed_contract is not null and provider_customer is not null)),
 drop constraint software_usage_terms_tenant_period_start_key,
 add unique(environment,tenant,period_start),
 add unique(signed_contract,period_start);

create function bifurcate_metering.require_siren_merchant() returns trigger
language plpgsql set search_path=pg_catalog as $$
begin
 if not exists(select from bifurcate_metering.siren_merchants
   where (provider,merchant)=(new.provider,new.merchant) and enabled for share)
 then raise exception 'unapproved merchant'; end if;
 return new;
end $$;
create trigger require_siren_merchant before insert on bifurcate_metering.software_usage_terms
 for each row when(new.environment='production') execute function bifurcate_metering.require_siren_merchant();
revoke all on function bifurcate_metering.require_siren_merchant() from public;

create or replace view bifurcate_metering.siren_sandbox_export as
 select t.quota_id,t.obligation as id,t.tenant,'re8ch:user:'||t.actor as payer,t.merchant,t.revision,t.provider,
 'usage'::text as mode,s.amount_minor,
 extract(epoch from q.starts_at)::text||'/'||extract(epoch from q.ends_at)::text as period,
 'bifurcate:'||q.id as closeout, s.closed_at+interval '1 day' as expires_at,t.revoked_at
 from bifurcate_metering.software_usage_terms t
 join bifurcate_metering.software_usage_statements s using(quota_id)
 join bifurcate_metering.quotas q on q.id=t.quota_id
 where t.environment='sandbox' and s.amount_minor>0 and (t.provider='paypal' or s.amount_minor>=50);
create or replace view bifurcate_metering.active_siren_terms as
 select t.tenant,t.actor,t.revision,t.obligation,t.quota_id,t.model_id,t.provider,t.merchant,t.signed_contract,t.provider_customer
 from bifurcate_metering.software_usage_terms t
 join bifurcate_metering.siren_merchants sm on sm.provider=t.provider and sm.merchant=t.merchant and sm.enabled
 join bifurcate_metering.quotas q on q.id=t.quota_id
 join bifurcate_metering.models m on m.id=q.model_id
 join billing.accounts a on a.id=q.consumer_account
 join billing.accounts supplier on supplier.id=m.owner_account
 where t.environment='production' and supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
 and t.revoked_at is null and t.approved_at<q.starts_at and t.period_start=q.starts_at
 and q.actor=t.actor and q.resource_ref=t.resource_ref and q.model_id=t.model_id
 and q.request_key='software-usage:'||t.obligation::text and q.capacity<=t.included+2000
 and a.owner_kind='organization' and a.owner_ref=t.tenant and q.allow_provider
 and q.ends_at=((q.starts_at at time zone 'UTC')+interval '1 month') at time zone 'UTC'
 and q.state='active' and q.starts_at<=now() and now()<q.ends_at
 and q.capacity-q.consumed>=1 and q.budget_atoms=0 and m.price_atoms=0 and m.active
 and m.name='siren-observer/observability.v1' and m.revision=t.revision
 and m.meter='catalog.siren.request' and m.measurement_unit='successful request' and m.bundle_quantity=1;

create or replace function payment_api.siren_consumer_quota(p_actor uuid,p_tenants text[],p_tenant text,p_plan text)
returns jsonb language sql security definer stable set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('allowed',true,'provider',t.provider,'merchant',t.merchant,
   'signed_contract',t.signed_contract,'provider_customer',t.provider_customer)
   from bifurcate_metering.active_siren_terms t
   where t.actor=p_actor and t.tenant=p_tenant and p_tenant=any(p_tenants) and t.revision=p_plan
 ),'{"allowed":false}'::jsonb)
$$;

-- Transactional outbox. The separate payment database must deduplicate
-- deliveries on obligation and verify the matching signed provider contract.
create table bifurcate_metering.siren_usage_exports (
 quota_id uuid primary key references bifurcate_metering.software_usage_statements,
 obligation uuid not null unique references bifurcate_metering.software_usage_terms(obligation),
 payload jsonb not null,
 exported_at timestamptz not null default clock_timestamp()
);
revoke all on bifurcate_metering.siren_merchants,bifurcate_metering.siren_usage_exports
 from public,payment_app_ro,payment_app_rw,payment_pgrst,anon,authenticated;

create function payment_api.export_siren_usage(p_quota uuid,p_provider text,p_merchant text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare
 t bifurcate_metering.software_usage_terms;
 s bifurcate_metering.software_usage_statements;
 result jsonb;
begin
 select * into strict t from bifurcate_metering.software_usage_terms where quota_id=p_quota for update;
 if t.environment<>'production' or t.revoked_at is not null
    or (p_provider,p_merchant) is distinct from (t.provider,t.merchant)
    or not exists(select from bifurcate_metering.siren_merchants
       where (provider,merchant)=(t.provider,t.merchant) and enabled for share)
 then raise exception 'unapproved usage export'; end if;

 select payload into result from bifurcate_metering.siren_usage_exports where quota_id=p_quota;
 if found then return result; end if;
 perform payment_api.close_software_usage(p_quota);
 select * into strict s from bifurcate_metering.software_usage_statements where quota_id=p_quota;
 -- Keep subminimum amounts on the statement without rounding up.
 if s.amount_minor=0 or (t.provider='stripe' and s.amount_minor<50) then return null; end if;
 result:=jsonb_build_object('obligation',t.obligation,'quota_id',p_quota,
   'tenant',t.tenant,'payer','re8ch:user:'||t.actor,'provider',t.provider,'merchant',t.merchant,
   'provider_customer',t.provider_customer,'signed_contract',t.signed_contract,
   'consent_sha256',t.consent_sha256,'revision',t.revision,
   'period_start',t.period_start,'period_end',t.period_start+interval '1 month',
   'amount_minor',s.amount_minor,'currency','USD','evidence_sha256',s.evidence_sha256);
 insert into bifurcate_metering.siren_usage_exports(quota_id,obligation,payload)
 values(p_quota,t.obligation,result);
 return result;
end $$;
revoke all on function payment_api.export_siren_usage(uuid,text,text)
 from public,payment_app_ro,payment_app_rw,payment_pgrst,anon,authenticated;
notify pgrst,'reload schema';
commit;
