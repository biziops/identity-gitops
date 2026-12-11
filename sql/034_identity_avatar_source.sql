-- Source selection is authenticated. Storage keys are written only by the avatar service.
begin;
create or replace function api.set_my_avatar_source(p_source text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id();
begin
  if v_user is null then raise exception 'authentication required' using errcode = '28000'; end if;
  if p_source not in ('generated', 'google', 'apple') then
    raise exception 'invalid avatar source';
  end if;
  if p_source in ('google', 'apple') and not exists(
    select 1 from auth.identities where user_id = v_user and provider = p_source) then
    raise exception 'provider is not linked';
  end if;
  update core.user_profiles set avatar_source = p_source,
    avatar_status = case when p_source = 'generated'
      and avatar_object_key is distinct from ('avatars/' || v_user::text || '/generated.jpg')
      then 'pending' else 'ready' end,
    avatar_object_key = case when p_source = 'generated'
      and avatar_object_key is distinct from ('avatars/' || v_user::text || '/generated.jpg')
      then null else avatar_object_key end,
    updated_at = now() where user_id = v_user;
  if p_source = 'generated' and exists(select 1 from core.user_profiles
      where user_id = v_user and avatar_object_key is null) then
    insert into core.avatar_jobs(user_id, status, next_attempt_at)
      values (v_user, 'pending', now())
      on conflict (user_id) do update set status = 'pending', next_attempt_at = now();
  end if;
  return api.my_profile();
end $$;
alter function api.set_my_avatar_source(text) owner to supabase_admin;
revoke all on function api.set_my_avatar_source(text) from public, anon;
grant execute on function api.set_my_avatar_source(text) to authenticated;
commit;
