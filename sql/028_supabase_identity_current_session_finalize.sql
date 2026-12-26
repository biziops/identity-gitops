-- Apply to re8ch_identity as supabase_admin after the auth-owner migration.
begin;
revoke create on schema api from supabase_auth_admin;
commit;
