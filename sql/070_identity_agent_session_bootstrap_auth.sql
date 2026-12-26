-- Apply as the GoTrue table owner before the identity-owner migration.
begin;
create or replace function auth.agent_first_login_eligible(p_user_id uuid,p_expected_email text)
returns boolean language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select exists(select 1 from auth.users u where u.id=p_user_id and u.deleted_at is null
  and u.email=p_expected_email and u.email_confirmed_at is not null
  and coalesce(u.encrypted_password,'')='' and u.last_sign_in_at is null
  and not exists(select 1 from auth.sessions s where s.user_id=u.id));
$$;
alter function auth.agent_first_login_eligible(uuid,text) owner to supabase_auth_admin;
revoke all on function auth.agent_first_login_eligible(uuid,text) from public,anon,authenticated,service_role;
grant execute on function auth.agent_first_login_eligible(uuid,text) to supabase_admin;
commit;
