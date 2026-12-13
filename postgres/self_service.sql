-- Optional upgrade for a shared Supabase database after identity.sql and billing.sql.
begin;
create function api.my_wallets() returns table(wallet_id uuid,unit text,minor_scale integer,available_atoms text)
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select a.id,a.unit,u.minor_scale,billing.gnc_balance(a.id)::text
 from billing.accounts a join billing.credit_units u on u.unit=a.unit
 where a.owner_kind='personal' and a.owner_ref=auth.uid()::text
 order by a.unit
$$;
create function api.my_journal(wallet_id uuid,section text default 'available',cursor_before text default 'start')
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select payment_api.credit_journal_page(auth.uid(),array[]::text[],wallet_id,section,cursor_before)
$$;
revoke all on function api.my_wallets(),api.my_journal(uuid,text,text) from public,anon,authenticated;
grant execute on function api.my_wallets(),api.my_journal(uuid,text,text) to authenticated;
notify pgrst,'reload schema';
commit;
