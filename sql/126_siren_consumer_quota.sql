begin;
-- Both the supplier admission check and the User Hub status must evaluate
-- the same window. The private view never grants measurement authority.
create view bifurcate_metering.active_siren_terms as
 select t.tenant,t.actor,t.revision,t.obligation,t.quota_id,t.model_id
 from bifurcate_metering.software_usage_terms t
 join bifurcate_metering.quotas q on q.id=t.quota_id
 join bifurcate_metering.models m on m.id=q.model_id
 join billing.accounts a on a.id=q.consumer_account
 join billing.accounts supplier on supplier.id=m.owner_account
 where supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
 and t.revoked_at is null and t.approved_at<q.starts_at and t.period_start=q.starts_at
 and q.actor=t.actor and q.resource_ref=t.resource_ref and q.model_id=t.model_id
 and q.request_key='software-usage:'||t.obligation::text and q.capacity<=t.included+2000
 and a.owner_kind='organization' and a.owner_ref=t.tenant and q.allow_provider
 and q.ends_at=((q.starts_at at time zone 'UTC')+interval '1 month') at time zone 'UTC'
 and q.state='active' and q.starts_at<=now() and now()<q.ends_at
 and q.capacity-q.consumed>=1 and q.budget_atoms=0 and m.price_atoms=0 and m.active
 and m.name='siren-observer/observability.v1' and m.revision=t.revision
 and m.meter='catalog.siren.request' and m.measurement_unit='successful request' and m.bundle_quantity=1;
revoke all on bifurcate_metering.active_siren_terms from public,payment_app_rw,payment_app_ro,payment_pgrst;

create or replace function payment_api.siren_software_quota(p_actor uuid,p_tenants text[],p_tenant text,p_payer text,p_plan text)
returns jsonb language sql security definer stable set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('allowed',true,'tenant',t.tenant,'payer',p_payer,
 'plan',t.revision,'quota_id',t.quota_id,'obligation_id',t.obligation)
 from bifurcate_metering.active_siren_terms t
 where p_actor is not null and 'siren-observer'=any(p_tenants)
 and bifurcate_metering.model_owner(t.model_id,p_actor,p_tenants)
 and t.tenant=p_tenant and t.revision=p_plan and p_payer='re8ch:user:'||t.actor::text),
 '{"allowed":false}'::jsonb)
$$;

create function payment_api.siren_consumer_quota(p_actor uuid,p_tenants text[],p_tenant text,p_plan text)
returns jsonb language sql security definer stable set search_path=pg_catalog as $$
 select jsonb_build_object('allowed',exists(
   select from bifurcate_metering.active_siren_terms t
   where t.actor=p_actor and t.tenant=p_tenant and p_tenant=any(p_tenants) and t.revision=p_plan
 ))
$$;
revoke all on function payment_api.siren_consumer_quota(uuid,text[],text,text) from public,anon,authenticated;
grant execute on function payment_api.siren_consumer_quota(uuid,text[],text,text) to payment_app_ro;
notify pgrst,'reload schema';
commit;
