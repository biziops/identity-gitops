begin;

-- Public cash tariffs have no Credit charge. A generic quota request may
-- allocate them only inside an approved Siren agreement window.
create function payment.check_siren_cash_window() returns trigger
language plpgsql security definer set search_path=pg_catalog as $$
declare rev text;
begin
 if tg_op='UPDATE' then
   if exists(select from bifurcate_metering.models m join billing.accounts seller on seller.id=m.owner_account
      where m.id in (old.model_id,new.model_id) and seller.owner_kind='organization'
      and seller.owner_ref='siren-observer' and seller.unit='CREDITS'
      and m.name='siren-observer/observability.v1' and m.price_atoms=0
      and m.revision in ('siren-monthly-v1','siren-usage-v1')) then
     raise exception 'signed Siren quota binding is immutable' using errcode='42501';
   end if;
   return new;
 end if;
 select m.revision into rev
 from bifurcate_metering.models m join billing.accounts seller on seller.id=m.owner_account
 where m.id=new.model_id and seller.owner_kind='organization' and seller.owner_ref='siren-observer'
 and seller.unit='CREDITS' and m.name='siren-observer/observability.v1' and m.price_atoms=0
 and m.revision in ('siren-monthly-v1','siren-usage-v1');
 if not found then return new; end if;
 if not exists (
  select from payment.siren_windows w join payment.siren_accounts a using(agreement)
  join billing.accounts buyer on buyer.id=new.consumer_account
  join bifurcate_metering.siren_merchants sm on sm.provider=a.provider and sm.merchant=a.merchant
  where sm.enabled and a.revoked_at is null and a.revision=rev and a.approved_at<=w.starts
    and a.payer='re8ch:user:'||new.actor and buyer.owner_kind='organization'
    and buyer.owner_ref=a.tenant and buyer.unit='CREDITS' and new.allow_provider
    and new.resource_ref='siren-observer/observability.v1' and new.budget_atoms=0
    and new.request_key='software-usage:'||w.obligation and w.starts=new.starts_at and w.ends=new.ends_at
 ) then raise exception 'signed Siren window required' using errcode='42501'; end if;
 return new;
end $$;
revoke all on function payment.check_siren_cash_window() from public,anon,authenticated,
 payment_pgrst,payment_app_rw,payment_app_ro,software_event_writer,software_contract_approver;
create trigger siren_cash_window before insert or update of
 id,model_id,consumer_account,actor,request_key,resource_ref,capacity,starts_at,ends_at,allow_provider,budget_atoms
 on bifurcate_metering.quotas
 for each row execute function payment.check_siren_cash_window();

commit;
