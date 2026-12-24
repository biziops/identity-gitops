begin;
-- Catalog Credit tariffs are tied to published app:<model> resources by 087.
-- A signed cash window uses its own contract resource and never creates such a tariff.
create or replace function bifurcate_metering.bind_software_usage_terms() returns trigger language plpgsql
set search_path=pg_catalog as $$
begin
 if tg_op='UPDATE' then
   if old.revoked_at is not null or new.revoked_at is null or
      (to_jsonb(new)-'revoked_at')<>(to_jsonb(old)-'revoked_at') then
     raise exception 'immutable usage terms';
   end if;
   new.revoked_at:=clock_timestamp();
   return new;
 end if;
 select acc.approved_at into new.approved_at
 from payment.siren_windows w join payment.siren_accounts acc using(agreement)
 where w.obligation=new.obligation and w.starts=new.period_start and acc.revoked_at is null
  and (acc.tenant,acc.payer,acc.signed_contract,acc.consent_sha256,acc.provider,acc.merchant,acc.provider_customer,acc.revision)=
   (new.tenant,'re8ch:user:'||new.actor,new.signed_contract,new.consent_sha256,new.provider,new.merchant,new.provider_customer,new.revision);
 if not found then
   new.approved_at:=clock_timestamp();
   if new.period_start<>date_trunc('month',new.period_start,'UTC') then raise exception 'legacy period must start at UTC month boundary'; end if;
 end if;
 if not exists (
   select 1 from bifurcate_metering.quotas q
   join bifurcate_metering.models m on m.id=q.model_id
   join billing.accounts a on a.id=q.consumer_account
   join billing.accounts supplier on supplier.id=m.owner_account
   where supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
   and m.name='siren-observer/observability.v1' and m.revision=new.revision
   and (m.meter='catalog.siren.request' or
       (m.meter='software.siren.request' and exists(
         select from payment.siren_windows w join payment.siren_accounts acc using(agreement)
         where w.obligation=new.obligation and w.starts=q.starts_at and w.ends=q.ends_at
           and acc.tenant=new.tenant and acc.payer='re8ch:user:'||new.actor
           and acc.revision=new.revision and acc.signed_contract=new.signed_contract
           and acc.provider=new.provider and acc.merchant=new.merchant
           and acc.consent_sha256=new.consent_sha256 and acc.revoked_at is null))) and m.measurement_unit='successful request'
   and m.bundle_quantity=1 and (q.capacity<=new.included+2000 or exists(
     select from payment.siren_windows where obligation=new.obligation and starts=q.starts_at and ends=q.ends_at))
   and q.starts_at=new.period_start and q.ends_at=payment.siren_end(new.obligation,new.period_start)
   and q.id=new.quota_id and q.actor=new.actor and q.model_id=new.model_id
   and a.owner_kind='organization' and a.owner_ref=new.tenant
   and q.allow_provider and q.resource_ref=new.resource_ref and q.request_key='software-usage:'||new.obligation::text
   and q.starts_at>=new.approved_at and q.state='active' and q.consumed=0
   and m.price_atoms=0 and q.budget_atoms=0
   for update of q
 ) then raise exception 'unapproved usage scope'; end if;
 return new;
end $$;
create or replace view bifurcate_metering.active_siren_terms as
 select t.tenant,t.actor,t.revision,t.obligation,t.quota_id,t.model_id,t.provider,t.merchant,t.signed_contract,t.provider_customer
 from bifurcate_metering.software_usage_terms t
 join bifurcate_metering.siren_merchants sm on sm.provider=t.provider and sm.merchant=t.merchant and sm.enabled
 join bifurcate_metering.quotas q on q.id=t.quota_id
 join bifurcate_metering.models m on m.id=q.model_id
 join billing.accounts a on a.id=q.consumer_account
 join billing.accounts supplier on supplier.id=m.owner_account
 where t.environment='production' and supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
 and t.revoked_at is null and t.approved_at<=q.starts_at and t.period_start=q.starts_at
 and q.actor=t.actor and q.resource_ref=t.resource_ref and q.model_id=t.model_id
 and q.request_key='software-usage:'||t.obligation::text and (q.capacity<=t.included+2000 or exists(
  select from payment.siren_windows w join payment.siren_accounts acc using(agreement)
  where w.obligation=t.obligation and w.starts=q.starts_at and w.ends=q.ends_at and acc.revoked_at is null))
 and a.owner_kind='organization' and a.owner_ref=t.tenant and q.allow_provider
 and q.ends_at=payment.siren_end(t.obligation,t.period_start)
 and q.state='active' and q.starts_at<=statement_timestamp() and statement_timestamp()<q.ends_at
 and q.capacity-q.consumed>=1 and q.budget_atoms=0 and m.price_atoms=0 and m.active
 and m.name='siren-observer/observability.v1' and m.revision=t.revision
 and (m.meter='catalog.siren.request' or
       (m.meter='software.siren.request' and exists(
         select from payment.siren_windows w join payment.siren_accounts acc using(agreement)
         where w.obligation=t.obligation and w.starts=q.starts_at and w.ends=q.ends_at
           and acc.tenant=t.tenant and acc.payer='re8ch:user:'||t.actor
           and acc.revision=t.revision and acc.signed_contract=t.signed_contract
           and acc.provider=t.provider and acc.merchant=t.merchant
           and acc.consent_sha256=t.consent_sha256 and acc.revoked_at is null))) and m.measurement_unit='successful request' and m.bundle_quantity=1;

commit;
