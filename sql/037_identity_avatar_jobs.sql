-- Internal worker claims one pending avatar. Only service JWTs may execute.
begin;
create or replace function api.claim_avatar_job()
returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid;
begin
  select j.user_id into v_user from core.avatar_jobs j
    join core.user_profiles p using(user_id)
    where ((j.status in ('pending','failed') and j.next_attempt_at <= now())
      or (j.status = 'running' and j.locked_at < now() - interval '30 minutes'))
      and p.avatar_source = 'generated' and p.avatar_object_key is null
    order by j.next_attempt_at, j.user_id
    for update of j skip locked limit 1;
  if v_user is null then return null; end if;
  update core.avatar_jobs set status = 'running', locked_at = now(),
    attempts = attempts + 1, updated_at = now() where user_id = v_user;
  return jsonb_build_object('userId', v_user);
end $$;
alter function api.claim_avatar_job() owner to supabase_admin;
revoke all on function api.claim_avatar_job() from public, anon, authenticated;
grant execute on function api.claim_avatar_job() to identity_service;

create or replace function api.finish_avatar_job(
  p_user_id uuid, p_object_key text, p_success boolean)
returns void language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  if p_success and p_object_key ~ ('^avatars/' || p_user_id::text || '/generated[.]jpg$') then
    update core.user_profiles set avatar_object_key = p_object_key,
      avatar_status = 'ready', updated_at = now()
      where user_id = p_user_id and avatar_source = 'generated';
    update core.avatar_jobs set status = 'complete', locked_at = null,
      updated_at = now() where user_id = p_user_id and status = 'running';
  elsif not p_success then
    update core.user_profiles set avatar_status = 'failed', updated_at = now()
      where user_id = p_user_id and avatar_source = 'generated';
    update core.avatar_jobs set status = 'failed', locked_at = null,
      next_attempt_at = now() + least(interval '1 hour',
        make_interval(mins => power(2, least(attempts, 5))::integer)),
      updated_at = now() where user_id = p_user_id and status = 'running';
  else
    raise exception 'invalid generated avatar object key';
  end if;
end $$;
alter function api.finish_avatar_job(uuid, text, boolean) owner to supabase_admin;
revoke all on function api.finish_avatar_job(uuid, text, boolean) from public, anon, authenticated;
grant execute on function api.finish_avatar_job(uuid, text, boolean) to identity_service;
commit;
