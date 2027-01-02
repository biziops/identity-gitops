-- Run within the isolated marketplace fixture transaction, after creating a subscription.
do $$
declare s marketplace_test.subscriptions; r jsonb; old_transfer uuid; before_refs jsonb; before_balances jsonb; wallet uuid; provider uuid;
begin
 select * into strict s from marketplace_test.subscriptions where status='active' limit 1;
 old_transfer:=s.transfer_id;
 select jsonb_agg(to_jsonb(t) order by source_ref) into before_refs from billing.gnc_transfer_refs t;
 select jsonb_object_agg(id::text,billing.gnc_balance(id)) into before_balances from billing.accounts;
 select account_id into strict wallet from marketplace_test.accounts where tenant_ref=s.tenant_ref;
 select a.account_id into strict provider from marketplace_test.accounts a join billing.services v on v.owner_tenant_ref=a.tenant_ref where v.service_ref=s.service_ref;
 begin
  perform payment_api.marketplace_test_cancel(gen_random_uuid(),array['foreign'],'foreign',s.id);
  raise exception 'cross-tenant cancellation allowed';
 exception when insufficient_privilege then null;end;
 begin
  perform payment_api.marketplace_test_cancel(gen_random_uuid(),array[]::text[],s.tenant_ref,s.id);
  raise exception 'forged tenant cancellation allowed';
 exception when insufficient_privilege then null;end;
 if not (select active from marketplace_test.entitlements where subscription_id=s.id) then raise exception 'denial revoked entitlement';end if;
 r:=payment_api.marketplace_test_cancel(gen_random_uuid(),array[s.tenant_ref],s.tenant_ref,s.id);
 if r is distinct from payment_api.marketplace_test_cancel(gen_random_uuid(),array[s.tenant_ref],s.tenant_ref,s.id) then raise exception 'cancel replay mismatch';end if;
 if (select status from marketplace_test.subscriptions where id=s.id)<>'cancelled' or (select active from marketplace_test.entitlements where subscription_id=s.id) is distinct from false then raise exception 'cancellation not atomic';end if;
 if (select transfer_id from marketplace_test.subscriptions where id=s.id) is distinct from old_transfer then raise exception 'cancellation changed settlement trace';end if;
 r:=payment_api.marketplace_test_buy(gen_random_uuid(),array[s.tenant_ref],s.tenant_ref,s.request_key,s.service_ref,wallet,provider,s.rate_id);
 if r->>'status'<>'cancelled' or (select active from marketplace_test.entitlements where subscription_id=s.id) then raise exception 'purchase replay resurrected entitlement';end if;
 if (select jsonb_agg(to_jsonb(t) order by source_ref) from billing.gnc_transfer_refs t) is distinct from before_refs then raise exception 'cancel or replay modified transfer ledger';end if;
 if (select jsonb_object_agg(id::text,billing.gnc_balance(id)) from billing.accounts) is distinct from before_balances then raise exception 'cancel or replay modified balances';end if;
end$$;
