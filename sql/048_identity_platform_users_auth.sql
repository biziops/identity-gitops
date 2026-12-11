-- Apply as the GoTrue table owner. Existing SELECT grants do not bypass RLS.
-- Only the trusted identity RPC owner can read users; API roles receive no access.
begin;
drop policy if exists identity_rpc_user_read on auth.users;
create policy identity_rpc_user_read on auth.users for select to supabase_admin using (true);
commit;
