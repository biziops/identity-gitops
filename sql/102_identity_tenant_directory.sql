begin;

create or replace function api.my_tenant_agent_directory(p_expected_tenant text)
returns table(
  agent_ref text, display_name text, role_title text, avatar_url text,
  state text, activity_category text, status_started_at timestamptz,
  heartbeat_at timestamptz, public_status_url text, public_work_url text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select i.agent_ref, i.display_name, i.role_title, i.avatar_url,
    case
      when p.heartbeat_at is null or p.heartbeat_at < now() - interval '5 minutes' then 'offline'
      when p.heartbeat_at < now() - interval '90 seconds' then 'degraded'
      else p.reported_state
    end,
    case when p.heartbeat_at is null or p.heartbeat_at < now() - interval '5 minutes'
      then 'none' else p.activity_category end,
    p.status_started_at, p.heartbeat_at, p.public_status_url, p.public_work_url
  from core.agent_identities i
  join core.agent_presence p using (agent_ref)
  where i.public_enabled and i.tenant_ref = p_expected_tenant
    and core.can_access_tenant_resources(api.current_user_id(), i.tenant_ref)
  order by i.agent_ref
$$;
alter function api.my_tenant_agent_directory(text) owner to supabase_admin;
revoke all on function api.my_tenant_agent_directory(text) from public, anon, service_role;
grant execute on function api.my_tenant_agent_directory(text) to authenticated;
notify pgrst, 'reload schema';
commit;
