begin;
set local lock_timeout='3s';
grant execute on function payment_api.billing_catalog_subscriptions(uuid,text[],text),
 payment_api.billing_catalog_usage(uuid,text[],text),payment_api.billing_catalog_earnings(uuid,text[],text),
 payment_api.billing_services_list(uuid,text[]),
 payment_api.billing_service_quote_reserve_idempotent(uuid,uuid,text[],text,text,timestamptz,text),
 payment_api.billing_service_quote_finish(uuid,uuid,text[],boolean) to re8ch_billing_owner;
set local role re8ch_billing_owner;
create view native_ledger.market as select null::uuid actor,null::text tenant,null::text op,
 null::jsonb args,null::jsonb result where false;
create function native_ledger.market_dispatch() returns trigger language plpgsql
security definer set search_path=pg_catalog,pg_temp as $$
declare scope text[]:=array_remove(array[new.tenant],null); a jsonb:=new.args;
begin
 if new.actor is null then raise insufficient_privilege; end if;
 case new.op
 when 'orders' then new.result:=commerce_api.order_list(new.actor);
 when 'order' then new.result:=commerce_api.order_get(new.actor,(a->>0)::uuid);
 when 'services' then new.result:=payment_api.billing_services_list(new.actor,scope);
 when 'subscriptions' then new.result:=payment_api.billing_catalog_subscriptions(new.actor,scope,new.tenant);
 when 'usage' then new.result:=payment_api.billing_catalog_usage(new.actor,scope,new.tenant);
 when 'earnings' then new.result:=payment_api.billing_catalog_earnings(new.actor,scope,new.tenant);
 when 'reserve' then
  if (a->>3) is null or (a->>3)::timestamptz>now()+interval '1 day' then
   raise invalid_parameter_value; end if;
  new.result:=payment_api.billing_service_quote_reserve_idempotent(
   (a->>0)::uuid,new.actor,scope,a->>1,a->>2,(a->>3)::timestamptz,a->>4);
 when 'confirm' then
  new.result:=payment_api.billing_service_quote_finish((a->>0)::uuid,new.actor,scope,true);
 else raise insufficient_privilege;
 end case;
 return new;
end$$;
revoke all on function native_ledger.market_dispatch() from public;
create trigger market_dispatch instead of insert on native_ledger.market
 for each row execute function native_ledger.market_dispatch();
revoke all on native_ledger.market from public,anon,authenticated,service_role;
grant select,insert on native_ledger.market to biziops_ledger_writer;
commit;
