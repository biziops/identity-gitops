begin;

-- Keep the original wallet transitions private. Only the existing payer role
-- can invoke this entry point. No account lookup by the provider's customer ID.
alter function payment_api.siren_wallet_request(text,text,text,jsonb) set schema payment;
revoke all on function payment.siren_wallet_request(text,text,text,jsonb)
 from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst,software_event_writer;

create function payment_api.siren_wallet_request(p_tenant text,p_payer text,p_action text,p_request jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 a payment.siren_accounts; w payment.siren_windows; o payment.siren_wallet_orders;
 discover boolean:=p_action='status' and p_request->>'mode'='prepaid'
   and p_request->>'contract'='' and p_request->>'provider'='';
 topup boolean:=p_action='topup' and p_request->>'mode'='prepaid' and p_request->>'amount_minor'='500';
begin
 if discover or topup then
   perform payment.siren_self_identity(p_tenant,p_payer);
   select acc.* into a from payment.siren_accounts acc
   join bifurcate_metering.siren_merchants sm using(provider,merchant)
   where acc.tenant=p_tenant and acc.payer=p_payer and acc.revision='siren-usage-v1'
     and acc.settlement='prepaid' and acc.revoked_at is null and sm.enabled for update of acc;
   if not found then
     if discover then return '{"status":"none"}'; end if;
   else
     select win.* into w from payment.siren_windows win
     join payment.siren_usage_consents c using(obligation)
     where win.agreement=a.agreement and win.starts<=statement_timestamp() and statement_timestamp()<win.ends
       and win.finalized_at is null and c.revoked_at is null
     order by win.starts desc limit 1;
     -- The settlement worker owns rollover. Never open a second agreement or
     -- create an approval when a previous payment could still settle.
     if not found then return '{"status":"reconciliation_required"}'; end if;
     begin
       select * into strict o from payment.siren_wallet_orders
       where agreement=a.agreement and mode='prepaid' and state='pending' and amount_minor=500;
     exception
       when no_data_found then null;
       when too_many_rows then return '{"status":"reconciliation_required"}';
     end;
     if o.order_id is not null and
        (o.obligation<>w.obligation or o.created_at<=clock_timestamp()-interval '5 hours')
     then return '{"status":"reconciliation_required"}'; end if;
     if discover then
       return jsonb_build_object('status','active','contract',w.obligation,'provider',a.provider,
        'currency','USD','balance_minor',a.balance_minor,'pending_key',coalesce(o.request_id::text,''));
     end if;
     if o.order_id is not null and o.request_id::text is distinct from p_request->>'idempotency_key'
     then return '{"status":"reconciliation_required"}'; end if;
   end if;
 end if;
 return payment.siren_wallet_request(p_tenant,p_payer,p_action,p_request);
end $$;
revoke all on function payment_api.siren_wallet_request(text,text,text,jsonb)
 from public,anon,authenticated,payment_app_ro,payment_app_rw,software_event_writer;
grant execute on function payment_api.siren_wallet_request(text,text,text,jsonb) to payment_pgrst;
notify pgrst,'reload schema';
commit;
