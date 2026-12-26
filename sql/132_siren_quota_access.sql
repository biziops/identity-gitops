begin;
-- Intersect the provider's actual paid period with independently approved
-- UTC usage terms. A checkout approval alone never unlocks service.
create function payment_api.software_quota_state(
 p_tenant text,p_payer text,p_plan text,p_proof jsonb,p_reference uuid
) returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 with consent as (
  select c.* from payment.siren_usage_consents c
  where c.tenant=p_tenant and c.payer=p_payer and c.revision=p_plan
    and c.revoked_at is null and c.period_start=date_trunc('month',statement_timestamp(),'UTC')
    and p_proof=jsonb_build_object(
      'quota_id',c.quota_id,'obligation_id',c.obligation,'provider',c.provider,
      'merchant',c.merchant,'provider_customer',c.provider_customer,
      'signed_contract',c.signed_contract,'consent_sha256',c.consent_sha256)
 ), approval as (
  select a.* from consent c join payment.software_contract_approvals a
    on (a.signed_contract,a.evidence_sha256,a.provider,a.merchant,a.customer,a.tenant,a.payer)=
       (c.signed_contract,c.consent_sha256,c.provider,c.merchant,c.provider_customer,c.tenant,c.payer)
  where c.revision='siren-monthly-v1' and a.revoked_at is null
 )
 select jsonb_build_object(
 'checkout_ready',exists(select from approval a where a.reference=p_reference
   and a.claimed_at is null and a.expires_at>statement_timestamp()),
 'allowed',p_reference is null and (
   exists(select from consent where revision='siren-usage-v1') or exists(
    select from approval a
    join payment.software_access_bindings b using(provider,merchant,subscription)
    join payment.software_access_events e using(provider,merchant,subscription)
    where a.claimed_at is not null and b.service='siren-observer/observability.v1'
      and (b.plan,b.tenant,b.payer,b.customer,b.provider_plan)=(p_plan,p_tenant,p_payer,a.customer,a.provider_plan)
      and b.amount_minor=900 and b.currency='USD' and b.period_months=1
      and e.kind='paid' and e.starts<=statement_timestamp() and statement_timestamp()<e.ends
      and not exists(select from payment.software_access_events x
        where (x.provider,x.merchant,x.subscription)=(b.provider,b.merchant,b.subscription)
          and x.kind='cancelled' and x.ends<=statement_timestamp())
      and e.amount_minor>coalesce((select sum(x.amount_minor) from payment.software_access_events x
        where (x.provider,x.merchant,x.subscription,x.charge)=(e.provider,e.merchant,e.subscription,e.charge)
          and x.kind='refunded'),0)
 )))
$$;
revoke all on function payment_api.software_quota_state(text,text,text,jsonb,uuid)
 from public,software_event_writer,payment_app_ro,payment_app_rw;
grant execute on function payment_api.software_quota_state(text,text,text,jsonb,uuid) to payment_pgrst;
notify pgrst,'reload schema';
commit;
