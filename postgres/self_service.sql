-- Optional upgrade for a shared Supabase database after identity.sql and billing.sql.
begin;
create function api.my_wallets() returns table(wallet_id uuid,unit text,minor_scale integer,available_atoms text)
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select a.id,a.unit,u.minor_scale,billing.gnc_balance(a.id)::text
 from billing.accounts a join billing.credit_units u on u.unit=a.unit
 where a.owner_kind='personal' and a.owner_ref=api.current_user_id()::text
 order by a.unit
$$;
create function api.my_journal(wallet_id uuid,section text default 'available',cursor_before text default 'start')
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.credit_journal_page(api.current_user_id(),array[]::text[],wallet_id,section,cursor_before)
$$;
revoke all on function api.my_wallets(),api.my_journal(uuid,text,text) from public,anon,authenticated;
grant execute on function api.my_wallets(),api.my_journal(uuid,text,text) to authenticated;
-- Member operations derive identity from Supabase. No caller-supplied actor,
-- organization lists, issuance, system wallets or resource observation endpoint.
create function api.bifurcate_model_register(p_owner_account uuid,p_name text,p_revision text,
 p_meter text,p_measurement_unit text,p_bundle_quantity numeric,p_price_atoms bigint,p_public boolean)
returns jsonb language sql volatile set default_transaction_isolation='serializable' security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_model_register(api.current_user_id(),array[]::text[],p_owner_account,p_name,p_revision,p_meter,p_measurement_unit,p_bundle_quantity,p_price_atoms,p_public)
$$;
revoke all on function api.bifurcate_model_register(uuid,text,text,text,text,numeric,bigint,boolean) from public,anon,authenticated;
grant execute on function api.bifurcate_model_register(uuid,text,text,text,text,numeric,bigint,boolean) to authenticated;
create function api.bifurcate_model_read(p_model uuid)
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_model_read(api.current_user_id(),array[]::text[],p_model)
$$;
revoke all on function api.bifurcate_model_read(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_model_read(uuid) to authenticated;
create function api.bifurcate_quota_create(p_model uuid,p_wallet uuid,p_resource_ref text,
 p_capacity numeric,p_starts timestamptz,p_ends timestamptz,p_allow_provider boolean,p_budget_atoms bigint,p_key text)
returns jsonb language sql volatile set default_transaction_isolation='serializable' security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_quota_create(api.current_user_id(),array[]::text[],p_model,p_wallet,p_resource_ref,p_capacity,p_starts,p_ends,p_allow_provider,p_budget_atoms,p_key)
$$;
revoke all on function api.bifurcate_quota_create(uuid,uuid,text,numeric,timestamptz,timestamptz,boolean,bigint,text) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_create(uuid,uuid,text,numeric,timestamptz,timestamptz,boolean,bigint,text) to authenticated;
create function api.bifurcate_quota_read(p_quota uuid)
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_quota_read(api.current_user_id(),array[]::text[],p_quota)
$$;
revoke all on function api.bifurcate_quota_read(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_read(uuid) to authenticated;
create function api.bifurcate_measurement_record(p_quota uuid,p_event_id text,p_quantity numeric,
 p_start timestamptz,p_end timestamptz,p_evidence_sha256 text)
returns jsonb language sql volatile set default_transaction_isolation='serializable' security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_measurement_record(api.current_user_id(),array[]::text[],p_quota,p_event_id,p_quantity,p_start,p_end,p_evidence_sha256)
$$;
revoke all on function api.bifurcate_measurement_record(uuid,text,numeric,timestamptz,timestamptz,text) from public,anon,authenticated;
grant execute on function api.bifurcate_measurement_record(uuid,text,numeric,timestamptz,timestamptz,text) to authenticated;
create function api.bifurcate_measurement_settle(p_measurement uuid)
returns jsonb language sql volatile set default_transaction_isolation='serializable' security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_measurement_settle(api.current_user_id(),array[]::text[],p_measurement)
$$;
revoke all on function api.bifurcate_measurement_settle(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_measurement_settle(uuid) to authenticated;
create function api.bifurcate_measurement_refund(p_measurement uuid,p_amount bigint,p_key text)
returns jsonb language sql volatile set default_transaction_isolation='serializable' security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_measurement_refund(api.current_user_id(),array[]::text[],p_measurement,p_amount,p_key)
$$;
revoke all on function api.bifurcate_measurement_refund(uuid,bigint,text) from public,anon,authenticated;
grant execute on function api.bifurcate_measurement_refund(uuid,bigint,text) to authenticated;
create function api.bifurcate_quota_close(p_quota uuid)
returns jsonb language sql volatile set default_transaction_isolation='serializable' security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_quota_close(api.current_user_id(),array[]::text[],p_quota)
$$;
revoke all on function api.bifurcate_quota_close(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_close(uuid) to authenticated;
create function api.bifurcate_quota_reconcile(p_quota uuid)
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.bifurcate_quota_reconcile(api.current_user_id(),array[]::text[],p_quota)
$$;
revoke all on function api.bifurcate_quota_reconcile(uuid) from public,anon,authenticated;
grant execute on function api.bifurcate_quota_reconcile(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
