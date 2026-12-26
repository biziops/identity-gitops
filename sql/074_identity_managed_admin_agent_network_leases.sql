begin;

-- Trusted provider workers discover only effective canonical leases. This
-- reads metadata; claiming, refreshing and entitlement decisions stay in the
-- existing private authorization protocol.
create function api.managed_admin_agent_network_leases()
returns setof jsonb language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
 select core.maa_meta(a)
 from core.managed_admin_agent_authorizations a
 where a.state in ('sealed','refreshing')
  and a.lease_until>clock_timestamp()
  and core.maa_live(a.id) is true
 order by a.id
 limit 10
$$;
alter function api.managed_admin_agent_network_leases() owner to supabase_admin;
revoke all on function api.managed_admin_agent_network_leases()
 from public,anon,authenticated,service_role;
grant execute on function api.managed_admin_agent_network_leases() to service_role;

notify pgrst,'reload schema';
commit;
