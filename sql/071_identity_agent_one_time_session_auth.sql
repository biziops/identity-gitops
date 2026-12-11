-- Apply as the GoTrue table owner before the identity-owner RPC upgrade.
begin;
create or replace function auth.agent_first_login_eligible(p_user_id uuid,p_expected_email text,p_require_empty_password boolean)
returns boolean language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select exists(select 1 from auth.users u where u.id=p_user_id and u.deleted_at is null
  and u.email=p_expected_email and u.email_confirmed_at is not null
  and case when p_require_empty_password then coalesce(u.encrypted_password,'')='' else true end
  and u.last_sign_in_at is null
  and not exists(select 1 from auth.sessions s where s.user_id=u.id)
  and not exists(select 1 from auth.refresh_tokens r where r.user_id::text=u.id::text));
$$;
alter function auth.agent_first_login_eligible(uuid,text,boolean) owner to supabase_auth_admin;
revoke all on function auth.agent_first_login_eligible(uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function auth.agent_first_login_eligible(uuid,text,boolean) to supabase_admin;
commit;
