-- A private, non-exclusive address on an existing UID. Never a proof of
-- ownership, message destination, login identity or recovery factor.
begin;
set local lock_timeout='3s';
alter table core.user_profiles add column unverified_email text
  check (unverified_email is null or (
    octet_length(unverified_email) between 3 and 254
    and unverified_email ~ '^[^[:cntrl:][:space:]@,;<>]+@[^[:cntrl:][:space:]@,;<>]+[.][^[:cntrl:][:space:]@,;<>]+$'
  ));

create function api.my_unverified_email() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare uid uuid := core.require_privacy_session(); result jsonb;
begin
  select jsonb_build_object('email',unverified_email,'verified',false)
    into strict result from core.user_profiles where user_id=uid;
  return result;
end $$;

create function api.set_my_unverified_email(p_email text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare uid uuid := core.require_privacy_session(); result jsonb;
begin
  -- Explicit null clears only this attribute. Never consult other users.
  update core.user_profiles set unverified_email=lower(btrim(p_email)),updated_at=now()
    where user_id=uid
    returning jsonb_build_object('email',unverified_email,'verified',false)
    into strict result;
  return result;
exception when check_violation then
  raise exception 'invalid optional contact' using errcode='22023';
end $$;

alter function api.my_unverified_email() owner to supabase_admin;
alter function api.set_my_unverified_email(text) owner to supabase_admin;
revoke all on function api.my_unverified_email(),api.set_my_unverified_email(text)
  from public,anon,authenticated;
grant execute on function api.my_unverified_email(),api.set_my_unverified_email(text)
  to authenticated;
notify pgrst,'reload schema';
commit;
