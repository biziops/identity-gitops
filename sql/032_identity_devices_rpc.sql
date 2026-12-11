-- Keep a durable per-device record while GoTrue remains the session authority.
begin;
grant select (id, user_id, created_at, updated_at, refreshed_at,
  not_after, ip, user_agent) on auth.sessions to supabase_admin;
grant select (session_id, revoked) on auth.refresh_tokens to supabase_admin;

create or replace function api.register_current_device(
  p_installation_id uuid, p_label text default '浏览器')
returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id(); v_session uuid;
        v_device uuid; v_started timestamptz; v_count integer;
begin
  v_session := nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb
    ->> 'session_id', '')::uuid;
  if v_user is null or v_session is null or p_installation_id is null then
    raise exception 'authenticated session required' using errcode = '28000';
  end if;
  if nullif(btrim(p_label), '') is null or length(btrim(p_label)) > 80 then
    raise exception 'invalid device label';
  end if;
  select created_at into v_started from auth.sessions
    where id = v_session and user_id = v_user;
  if not found then raise exception 'session no longer active' using errcode = '42501'; end if;
  insert into core.user_devices(user_id, installation_id, label)
  values (v_user, p_installation_id, btrim(p_label))
  on conflict (user_id, installation_id) do update
    set label = excluded.label, last_seen_at = now()
  returning id into v_device;
  insert into core.user_session_history(session_id, user_id, device_id, started_at)
  values (v_session, v_user, v_device, v_started)
  on conflict (session_id) do update set last_seen_at = now()
    where core.user_session_history.user_id = v_user
      and core.user_session_history.device_id = v_device;
  get diagnostics v_count = row_count;
  if v_count <> 1 then raise exception 'session is bound to another device'; end if;
  return jsonb_build_object('deviceId', v_device, 'sessionId', v_session);
end $$;
alter function api.register_current_device(uuid, text) owner to supabase_admin;
revoke all on function api.register_current_device(uuid, text) from public, anon;
grant execute on function api.register_current_device(uuid, text) to authenticated;

create or replace function api.my_device_sessions()
returns jsonb language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  with rows as (
    select coalesce(s.id, h.session_id) session_id,
      coalesce(s.created_at, h.started_at) started_at,
      s.updated_at, s.refreshed_at, s.ip::text ip, s.user_agent,
      d.id device_id, d.label device_label, d.first_seen_at, d.last_seen_at,
      (s.id is not null and (s.not_after is null or s.not_after > now())
        and exists(select 1 from auth.refresh_tokens t
          where t.session_id = s.id and t.revoked = false)) active,
      s.id::text = nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb
        ->> 'session_id', '') current,
      h.ended_at
    from auth.sessions s full join core.user_session_history h on h.session_id = s.id
    left join core.user_devices d on d.id = h.device_id
    where coalesce(s.user_id, h.user_id) = api.current_user_id()
    order by coalesce(s.created_at, h.started_at) desc limit 50
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'sessionId', session_id, 'deviceId', device_id,
    'deviceLabel', device_label, 'firstSeenAt', first_seen_at,
    'lastSeenAt', last_seen_at, 'createdAt', started_at,
    'updatedAt', updated_at, 'refreshedAt', refreshed_at,
    'ip', ip, 'userAgent', user_agent,
    'active', active, 'current', current,
    'endedAt', coalesce(ended_at, case when not active then last_seen_at end))
    order by started_at desc), '[]'::jsonb) from rows
$$;
alter function api.my_device_sessions() owner to supabase_admin;
revoke all on function api.my_device_sessions() from public, anon;
grant execute on function api.my_device_sessions() to authenticated;

create or replace function core.prune_user_session_history()
returns integer language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_count integer;
begin
  delete from core.user_session_history h
    where h.last_seen_at < now() - interval '90 days'
      and not exists(select 1 from auth.sessions s where s.id = h.session_id);
  get diagnostics v_count = row_count;
  return v_count;
end $$;
alter function core.prune_user_session_history() owner to supabase_admin;
revoke all on function core.prune_user_session_history() from public, anon, authenticated;
commit;
