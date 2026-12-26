-- Installer-only sandbox cancellation never refunds an already posted transfer.
create function payment_api.marketplace_test_cancel(p_actor uuid,p_tenants text[],p_tenant text,p_subscription uuid)
returns jsonb language plpgsql set search_path=pg_catalog,pg_temp as $$
declare s marketplace_test.subscriptions;
begin
 if p_actor is null or p_tenant is null or not coalesce(p_tenant=any(p_tenants),false) then
  raise exception 'tenant denied' using errcode='42501';
 end if;
 select * into s from marketplace_test.subscriptions where id=p_subscription and tenant_ref=p_tenant for update;
 if not found then raise exception 'subscription denied' using errcode='42501';end if;
 update marketplace_test.subscriptions set status='cancelled' where id=s.id;
 update marketplace_test.entitlements set active=false where subscription_id=s.id;
 return jsonb_build_object('id',s.id,'status','cancelled','entitlement_active',false,'transfer_id',s.transfer_id);
end $$;
revoke all on function payment_api.marketplace_test_cancel(uuid,text[],text,uuid) from public;
