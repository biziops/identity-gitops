-- Install as the billing owner. The separate login only sees an empty
-- view and can invoke the fixed personal-account operations below.
begin;
create schema native_ledger;
revoke all on schema native_ledger from public;
create view native_ledger.calls as select null::uuid actor,null::text op,
 null::jsonb args,null::jsonb result where false;
create function native_ledger.dispatch() returns trigger language plpgsql
security definer set search_path=pg_catalog,pg_temp as $$
begin
 if new.actor is null or new.args is null then raise insufficient_privilege; end if;
 case new.op
 when 'my_wallets' then
 select coalesce(jsonb_agg(jsonb_build_object('wallet_id',a.id,'unit',a.unit,
  'minor_scale',u.minor_scale,'available_atoms',billing.gnc_balance(a.id)::text) order by a.unit),'[]')
 into new.result from billing.accounts a join billing.credit_units u on u.unit=a.unit
 where a.owner_kind='personal' and a.owner_ref=new.actor::text;
 when 'my_journal' then
 new.result:=payment_api.credit_journal_page(new.actor,array[]::text[],(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text);
 when 'bifurcate_model_register' then
 new.result:=payment_api.bifurcate_model_register(new.actor,array[]::text[],(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text,(new.args->>3)::text,(new.args->>4)::text,(new.args->>5)::numeric,(new.args->>6)::bigint,(new.args->>7)::boolean);
 when 'bifurcate_model_read' then
 new.result:=payment_api.bifurcate_model_read(new.actor,array[]::text[],(new.args->>0)::uuid);
 when 'bifurcate_quota_create' then
 new.result:=payment_api.bifurcate_quota_create(new.actor,array[]::text[],(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::text,(new.args->>3)::numeric,(new.args->>4)::timestamptz,(new.args->>5)::timestamptz,(new.args->>6)::boolean,(new.args->>7)::bigint,(new.args->>8)::text);
 when 'bifurcate_quota_read' then
 new.result:=payment_api.bifurcate_quota_read(new.actor,array[]::text[],(new.args->>0)::uuid);
 when 'bifurcate_measurement_record' then
 new.result:=payment_api.bifurcate_measurement_record(new.actor,array[]::text[],(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::numeric,(new.args->>3)::timestamptz,(new.args->>4)::timestamptz,(new.args->>5)::text);
 when 'bifurcate_measurement_settle' then
 new.result:=payment_api.bifurcate_measurement_settle(new.actor,array[]::text[],(new.args->>0)::uuid);
 when 'bifurcate_measurement_refund' then
 new.result:=payment_api.bifurcate_measurement_refund(new.actor,array[]::text[],(new.args->>0)::uuid,(new.args->>1)::bigint,(new.args->>2)::text);
 when 'bifurcate_quota_close' then
 new.result:=payment_api.bifurcate_quota_close(new.actor,array[]::text[],(new.args->>0)::uuid);
 when 'bifurcate_quota_reconcile' then
 new.result:=payment_api.bifurcate_quota_reconcile(new.actor,array[]::text[],(new.args->>0)::uuid);
 else raise insufficient_privilege;
 end case;
 return new;
end$$;
revoke all on function native_ledger.dispatch() from public;
create trigger dispatch instead of insert on native_ledger.calls
for each row execute function native_ledger.dispatch();
revoke all on native_ledger.calls from public;
grant usage on schema native_ledger to biziops_ledger_writer;
grant select,insert on native_ledger.calls to biziops_ledger_writer;
commit;
