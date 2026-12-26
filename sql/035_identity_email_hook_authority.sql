-- GoTrue's send-email hook calls this via a service JWT. It never authorizes
-- an OAuth assertion's email as a contact or email login identity.
begin;
do $$ begin
  if not exists(select 1 from pg_roles where rolname = 'identity_service') then
    create role identity_service nologin;
  end if;
end $$;
grant identity_service to authenticator;
grant usage on schema api to identity_service;
create or replace function api.email_hook_authorization(
  p_user_id uuid, p_email text, p_action text)
returns boolean language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_email text := lower(btrim(p_email));
begin
  if p_action in ('magiclink', 'email', 'recovery', 'email_otp') then
    return exists(select 1 from core.verified_contacts c
      where c.user_id = p_user_id and c.email = v_email);
  end if;
  if p_action = 'email_change' then
    return exists(select 1 from core.pending_contact_verifications p
      where p.user_id = p_user_id and p.email = v_email and p.expires_at > now());
  end if;
  return false;
end $$;
alter function api.email_hook_authorization(uuid, text, text) owner to supabase_admin;
revoke all on function api.email_hook_authorization(uuid, text, text) from public, anon, authenticated;
grant execute on function api.email_hook_authorization(uuid, text, text) to identity_service;
commit;
