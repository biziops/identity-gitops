-- Apply to re8ch_identity as supabase_admin before the auth-owner migration.
begin;
grant create on schema api to supabase_auth_admin;
commit;
