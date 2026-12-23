begin;
-- Only the registry consumes this binding. Never include the proof in the
-- HTTP response to UserHub or the supplier.
create view bifurcate_metering.siren_quota_proofs as
 select t.*,jsonb_build_object(
   'quota_id',t.quota_id,'obligation_id',t.obligation,'provider',t.provider,
   'merchant',t.merchant,'provider_customer',t.provider_customer,
   'signed_contract',t.signed_contract,'consent_sha256',c.consent_sha256) as proof
 from bifurcate_metering.active_siren_terms t
 join bifurcate_metering.software_usage_terms c using(quota_id);
revoke all on bifurcate_metering.siren_quota_proofs from public,payment_app_ro,payment_app_rw,payment_pgrst;

create or replace function payment_api.siren_consumer_quota(p_actor uuid,p_tenants text[],p_tenant text,p_plan text)
returns jsonb language sql security definer stable set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('allowed',true,'provider',t.provider,'merchant',t.merchant,
   'signed_contract',t.signed_contract,'provider_customer',t.provider_customer,'proof',t.proof)
   from bifurcate_metering.siren_quota_proofs t
   where t.actor=p_actor and t.tenant=p_tenant and p_tenant=any(p_tenants) and t.revision=p_plan
 ),'{"allowed":false}'::jsonb)
$$;

create or replace function payment_api.siren_software_quota(p_actor uuid,p_tenants text[],p_tenant text,p_payer text,p_plan text)
returns jsonb language sql security definer stable set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('allowed',true,'tenant',t.tenant,'payer',p_payer,
 'plan',t.revision,'quota_id',t.quota_id,'obligation_id',t.obligation,'proof',t.proof)
 from bifurcate_metering.siren_quota_proofs t
 where p_actor is not null and 'siren-observer'=any(p_tenants)
 and bifurcate_metering.model_owner(t.model_id,p_actor,p_tenants)
 and t.tenant=p_tenant and t.revision=p_plan and p_payer='re8ch:user:'||t.actor::text),
 '{"allowed":false}'::jsonb)
$$;
notify pgrst,'reload schema';
commit;
