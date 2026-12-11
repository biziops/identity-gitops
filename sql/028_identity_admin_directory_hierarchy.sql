-- Admin directory is a read-only projection of the existing single membership table.
-- Writes still require AAL2 in set_organization_member.
create or replace function api.admin_directory(
  p_limit integer default 50, p_offset integer default 0, p_query text default null
)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_orgs jsonb; v_users jsonb;
        v_query text := nullif(lower(btrim(p_query)), '');
begin
  if not core.is_platform_admin(v_actor) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 or p_offset is null or p_offset < 0 then
    raise exception 'invalid pagination';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'tenantRef', o.tenant_ref, 'displayName', o.display_name, 'kind', o.kind,
    'parentRef', o.parent_ref, 'status', o.status,
    'ownerEmail', u.email,
    'memberCount', (select count(*) from core.organization_members m
      where m.tenant_ref = o.tenant_ref and m.status = 'active'))
    order by o.created_at, o.tenant_ref), '[]'::jsonb) into v_orgs
  from (select tenant_ref, display_name, kind, parent_ref, status,
               personal_owner_id, created_at
        from core.organizations
        where parent_ref = 'admin'
          and (v_query is null or lower(display_name) like '%' || v_query || '%'
            or lower(tenant_ref) like '%' || v_query || '%'
            or exists(select 1 from auth.users owner
              where owner.id = personal_owner_id
                and lower(owner.email) like '%' || v_query || '%'))
        order by created_at, tenant_ref limit p_limit offset p_offset) o
  left join auth.users u on u.id = o.personal_owner_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', u.id, 'email', u.email, 'createdAt', u.created_at,
    'personalOrg', (select o.tenant_ref from core.organizations o
      where o.personal_owner_id = u.id and o.kind = 'personal' limit 1),
    'memberships', coalesce((select jsonb_agg(jsonb_build_object(
      'tenantRef', m.tenant_ref, 'displayName', o.display_name,
      'kind', o.kind, 'role', m.role, 'status', m.status)
      order by o.kind, o.display_name)
      from core.organization_members m
      join core.organizations o on o.tenant_ref = m.tenant_ref
      where m.user_id = u.id and m.status = 'active'), '[]'::jsonb))
    order by u.created_at, u.id), '[]'::jsonb) into v_users
  from (select id, email, created_at from auth.users
        where v_query is null or lower(coalesce(email, '')) like '%' || v_query || '%'
          or id::text like '%' || v_query || '%'
        order by created_at, id limit p_limit offset p_offset) u;
  return jsonb_build_object('organizations', v_orgs, 'users', v_users);
end $$;
alter function api.admin_directory(integer, integer, text) owner to supabase_admin;
revoke all on function api.admin_directory(integer, integer, text) from public;
grant execute on function api.admin_directory(integer, integer, text) to authenticated;
