-- Installer supplies local Billing endpoint settings and provisions the private
-- postgres_fdw user mapping atomically. No credential belongs in this source.
begin;
create extension if not exists postgres_fdw;
create schema biziops_billing_projection authorization supabase_admin;
revoke all on schema biziops_billing_projection from public,anon,authenticated,service_role;
do $$ begin
 execute format('create server biziops_native_billing foreign data wrapper postgres_fdw options (host %L,port %L,dbname %L,sslmode %L)',
  current_setting('biziops.billing_host'),current_setting('biziops.billing_port'),current_setting('biziops.billing_database'),'require');
end $$;
grant usage on foreign server biziops_native_billing to supabase_admin;
create foreign table biziops_billing_projection.wallet_positions(
 id uuid,owner_kind text,owner_ref text,unit text,balance text
) server biziops_native_billing options(schema_name 'billing',table_name 'identity_wallet_positions',updatable 'false');
alter foreign table biziops_billing_projection.wallet_positions owner to supabase_admin;
revoke all on biziops_billing_projection.wallet_positions from public,anon,authenticated,service_role;
create or replace function api.credits_wallets() returns jsonb
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select jsonb_build_object('wallets',coalesce(jsonb_agg(jsonb_build_object(
  'id',w.id,'ownerKind',w.owner_kind,'ownerRef',w.owner_ref,'unit',w.unit,'balance',w.balance)
  order by w.owner_kind,w.unit,w.id),'[]'::jsonb))
 from biziops_billing_projection.wallet_positions w
 where exists(select 1 from auth.users u where u.id=api.current_user_id() and u.deleted_at is null)
  and ((w.owner_kind='personal' and w.owner_ref=api.current_user_id()::text)
   or (w.owner_kind='organization' and core.can_access_tenant_resources(api.current_user_id(),w.owner_ref)))
$$;
alter function api.credits_wallets() owner to supabase_admin;
revoke all on function api.credits_wallets() from public,anon,service_role;
grant execute on function api.credits_wallets() to authenticated;
notify pgrst,'reload schema';
commit;
