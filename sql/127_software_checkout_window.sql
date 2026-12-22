begin;
-- Stable for provider retries. Reserve a delivery margin before approval expiry.
create or replace function payment_api.software_contract_checkout(p_reference uuid,p_tenant text,p_payer text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((
  select jsonb_build_object('provider',a.provider,'merchant',a.merchant,'customer',a.customer,
    'provider_plan',a.provider_plan,'plan',o.plan,'service',o.service,'amount_minor',o.amount_minor,'currency',o.currency,
    'signed_contract',a.signed_contract,'checkout_expires',w.deadline)
  from payment.software_contract_approvals a join payment.software_contract_offers o using(provider,provider_plan)
  cross join lateral (
    select floor(extract(epoch from least(a.expires_at-interval '15 minutes',
                                          a.approved_at+interval '4 hours')))::bigint as deadline
  ) w
  where w.deadline>=extract(epoch from statement_timestamp()+interval '31 minutes')
    and a.reference=p_reference and a.tenant=p_tenant and a.payer=p_payer
    and a.revoked_at is null and a.claimed_at is null and a.expires_at>statement_timestamp()
    and a.approved_at>statement_timestamp()-interval '3 hours'
 ),'{}'::jsonb)
$$;
revoke all on function payment_api.software_contract_checkout(uuid,text,text) from public,payment_app_ro;
grant execute on function payment_api.software_contract_checkout(uuid,text,text) to payment_app_rw;

notify pgrst,'reload schema';
commit;
