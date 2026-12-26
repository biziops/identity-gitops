-- Called only by the authenticated avatar upload gateway after COS confirms the object.
begin;
create or replace function api.commit_avatar_upload(p_user_id uuid, p_object_key text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  if p_user_id is null or p_object_key !~ ('^avatars/' || p_user_id::text || '/[a-f0-9]{32}[.]jpg$') then
    raise exception 'invalid avatar object key';
  end if;
  update core.user_profiles set avatar_source = 'upload',
    avatar_object_key = p_object_key, avatar_status = 'ready', updated_at = now()
    where user_id = p_user_id;
  if not found then raise exception 'user profile not found'; end if;
  return jsonb_build_object('objectKey', p_object_key);
end $$;
alter function api.commit_avatar_upload(uuid, text) owner to supabase_admin;
revoke all on function api.commit_avatar_upload(uuid, text) from public, anon, authenticated;
grant execute on function api.commit_avatar_upload(uuid, text) to identity_service;
commit;
