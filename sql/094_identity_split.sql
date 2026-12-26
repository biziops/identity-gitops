-- Install with a private mapping on a dedicated server. Never upgrade
-- the permissions of the existing read-only wallet projection.
begin;
create schema native_ledger;
revoke all on schema native_ledger from public;
create foreign table native_ledger.calls(actor uuid,op text,args jsonb,result jsonb)
 server biziops_ledger_writer options(schema_name 'native_ledger',table_name 'calls');
-- The GoTrue table owner alone can see session rows under RLS.
create function native_ledger.session_actor() returns uuid language sql stable
security definer set search_path=pg_catalog,pg_temp as $$
 select s.user_id from auth.sessions s join auth.users u on u.id=s.user_id
 where s.id=(current_setting('request.jwt.claims',true)::jsonb->>'session_id')::uuid
 and s.user_id=(current_setting('request.jwt.claims',true)::jsonb->>'sub')::uuid and (s.not_after is null or s.not_after>statement_timestamp())
 and u.deleted_at is null and (u.banned_until is null or u.banned_until<=statement_timestamp());
$$;
revoke all on function native_ledger.session_actor() from public,anon,authenticated;

create function native_ledger.call(op_name text,params jsonb) returns jsonb
language plpgsql set search_path=pg_catalog,pg_temp as $$
declare uid uuid; result_value jsonb;
begin
 uid:=native_ledger.session_actor();
 if uid is null then raise insufficient_privilege using message='active session required'; end if;
 insert into native_ledger.calls(actor,op,args) values(uid,op_name,params)
 returning result into result_value;
 return result_value;
end$$;
revoke all on function native_ledger.call(text,jsonb) from public,anon,authenticated;
create function api.my_wallets() returns table(wallet_id uuid,unit text,minor_scale integer,available_atoms text)
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select * from jsonb_to_recordset(native_ledger.call('my_wallets',jsonb_build_array())) as w(wallet_id uuid,unit text,minor_scale integer,available_atoms text)
$$;
revoke all on function api.my_wallets() from public,anon,authenticated;
grant execute on function api.my_wallets() to authenticated;
create function api.my_journal(wallet_id uuid,section text default 'available',cursor_before text default 'start') returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('my_journal',jsonb_build_array(wallet_id,section,cursor_before))
$$;
revoke all on function api.my_journal(uuid,text,text) from public,anon,authenticated;
grant execute on function api.my_journal(uuid,text,text) to authenticated;
create function api.bifurcate_model_register(p_owner_account uuid,p_name text,p_revision text,
 p_meter text,p_measurement_unit text,p_bundle_quantity numeric,p_price_atoms bigint,p_public boolean) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_model_register',jsonb_build_array(p_owner_account,p_name,p_revision,p_meter,p_measurement_unit,p_bundle_quantity,p_price_atoms,p_public))
$$;
revoke all on function api.bifurcate_model_register(uuid,text,text,text,text,numeric,bigint,boolean) from public,anon,authenticated;
grant execute on function api.bifurcate_model_register(uuid,text,text,text,text,numeric,bigint,boolean) to authenticated;
create function api.bifurcate_model_read(p_model uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_model_read',jsonb_build_array(p_model))
$$;
revoke all on function api.bifurcate_model_read(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_model_read(uuid) to authenticated;
create function api.bifurcate_quota_create(p_model uuid,p_wallet uuid,p_resource_ref text,
 p_capacity numeric,p_starts timestamptz,p_ends timestamptz,p_allow_provider boolean,p_budget_atoms bigint,p_key text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_quota_create',jsonb_build_array(p_model,p_wallet,p_resource_ref,p_capacity,p_starts,p_ends,p_allow_provider,p_budget_atoms,p_key))
$$;
revoke all on function api.bifurcate_quota_create(uuid,uuid,text,numeric,timestamptz,timestamptz,boolean,bigint,text) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_create(uuid,uuid,text,numeric,timestamptz,timestamptz,boolean,bigint,text) to authenticated;
create function api.bifurcate_quota_read(p_quota uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_quota_read',jsonb_build_array(p_quota))
$$;
revoke all on function api.bifurcate_quota_read(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_read(uuid) to authenticated;
create function api.bifurcate_measurement_record(p_quota uuid,p_event_id text,p_quantity numeric,
 p_start timestamptz,p_end timestamptz,p_evidence_sha256 text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_measurement_record',jsonb_build_array(p_quota,p_event_id,p_quantity,p_start,p_end,p_evidence_sha256))
$$;
revoke all on function api.bifurcate_measurement_record(uuid,text,numeric,timestamptz,timestamptz,text) from public,anon,authenticated;
grant execute on function api.bifurcate_measurement_record(uuid,text,numeric,timestamptz,timestamptz,text) to authenticated;
create function api.bifurcate_measurement_settle(p_measurement uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_measurement_settle',jsonb_build_array(p_measurement))
$$;
revoke all on function api.bifurcate_measurement_settle(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_measurement_settle(uuid) to authenticated;
create function api.bifurcate_measurement_refund(p_measurement uuid,p_amount bigint,p_key text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_measurement_refund',jsonb_build_array(p_measurement,p_amount,p_key))
$$;
revoke all on function api.bifurcate_measurement_refund(uuid,bigint,text) from public,anon,authenticated;
grant execute on function api.bifurcate_measurement_refund(uuid,bigint,text) to authenticated;
create function api.bifurcate_quota_close(p_quota uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_quota_close',jsonb_build_array(p_quota))
$$;
revoke all on function api.bifurcate_quota_close(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_close(uuid) to authenticated;
create function api.bifurcate_quota_reconcile(p_quota uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_quota_reconcile',jsonb_build_array(p_quota))
$$;
revoke all on function api.bifurcate_quota_reconcile(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_reconcile(uuid) to authenticated;
-- The installer transfers this function only, inside the same transaction.
reset role;
alter function native_ledger.session_actor() owner to supabase_auth_admin;
do $$begin
 execute format('grant execute on function native_ledger.session_actor() to %I',
 (select pg_get_userbyid(nspowner) from pg_namespace where nspname='native_ledger'));
end$$;
notify pgrst,'reload schema';
commit;
