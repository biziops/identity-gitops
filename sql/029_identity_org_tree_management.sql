-- Hierarchical organization authority. All grants remain in organization_members.
begin;

create or replace function core.can_manage_org(
  p_user_id uuid, p_tenant_ref text, p_owner_only boolean default false
) returns boolean language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  with recursive ancestors(tenant_ref, parent_ref, depth) as (
    select tenant_ref, parent_ref, 0 from core.organizations
      where tenant_ref = p_tenant_ref and status = 'active'
    union all
    select p.tenant_ref, p.parent_ref, a.depth + 1
      from core.organizations p join ancestors a on p.tenant_ref = a.parent_ref
      where p.status = 'active' and a.depth < 50
  )
  select exists(select 1 from ancestors a
    join core.organization_members m on m.tenant_ref = a.tenant_ref
    where m.user_id = p_user_id and m.status = 'active'
      and (m.role = 'owner' or (not p_owner_only and m.role = 'admin')))
$$;
alter function core.can_manage_org(uuid, text, boolean) owner to supabase_admin;
revoke all on function core.can_manage_org(uuid, text, boolean) from public, anon, authenticated;

create or replace function api.organization_directory(
  p_root_ref text, p_limit integer default 100, p_offset integer default 0
) returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_orgs jsonb; v_users jsonb;
        v_root core.organizations;
begin
  if p_limit is null or p_limit < 1 or p_limit > 250 or p_offset is null or p_offset < 0 then
    raise exception 'invalid pagination';
  end if;
  select * into v_root from core.organizations where tenant_ref = p_root_ref and status = 'active';
  if not found then raise exception 'organization not found'; end if;
  if not core.can_manage_org(v_actor, p_root_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  with recursive descendants as (
    select o.*, 0 depth from core.organizations o where o.tenant_ref = p_root_ref
    union all
    select o.*, d.depth + 1 from core.organizations o
      join descendants d on o.parent_ref = d.tenant_ref
      where o.status = 'active' and d.depth < 50
  ), page as (
    select * from descendants where depth > 0 order by depth, created_at, tenant_ref
      limit p_limit offset p_offset
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'tenantRef', o.tenant_ref, 'displayName', o.display_name, 'kind', o.kind,
    'parentRef', o.parent_ref, 'status', o.status,
    'createdAt', o.created_at, 'updatedAt', o.updated_at,
    'ownerId', o.personal_owner_id, 'ownerEmail', u.email, 'memberCount',
      (select count(*) from core.organization_members m
       where m.tenant_ref = o.tenant_ref and m.status = 'active'))
    order by o.depth, o.created_at, o.tenant_ref), '[]'::jsonb) into v_orgs
  from page o left join auth.users u on u.id = o.personal_owner_id;
  with recursive descendants as (
    select tenant_ref, 0 depth from core.organizations where tenant_ref = p_root_ref
    union all
    select o.tenant_ref, d.depth + 1 from core.organizations o
      join descendants d on o.parent_ref = d.tenant_ref
      where o.status = 'active' and d.depth < 50
  ), page as (
    select u.id, u.email, u.created_at from auth.users u
    where exists(select 1 from core.organization_members m
      join descendants d on d.tenant_ref = m.tenant_ref
      where m.user_id = u.id and m.status = 'active')
    order by u.created_at, u.id limit p_limit offset p_offset
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', u.id, 'email', u.email, 'createdAt', u.created_at,
    'personalOrg', (select o.tenant_ref from core.organizations o
      where o.personal_owner_id = u.id and o.kind = 'personal' limit 1),
    'memberships', coalesce((select jsonb_agg(jsonb_build_object(
      'tenantRef', m.tenant_ref, 'role', m.role, 'kind', o.kind,
      'status', m.status, 'permissions', m.permissions,
      'createdAt', m.created_at, 'updatedAt', m.updated_at)
      order by o.display_name)
      from core.organization_members m
      join core.organizations o on o.tenant_ref = m.tenant_ref
      where m.user_id = u.id and m.status = 'active'
        and (o.tenant_ref = p_root_ref or exists(
          with recursive chain as (
            select tenant_ref, parent_ref, 0 depth from core.organizations
              where tenant_ref = o.tenant_ref
            union all
            select parent.tenant_ref, parent.parent_ref, chain.depth + 1
              from core.organizations parent join chain on parent.tenant_ref = chain.parent_ref
              where chain.depth < 50
          ) select 1 from chain where tenant_ref = p_root_ref))), '[]'::jsonb))
    order by u.created_at, u.id), '[]'::jsonb) into v_users from page u;
  return jsonb_build_object(
    'root', jsonb_build_object('tenantRef', v_root.tenant_ref,
      'displayName', v_root.display_name, 'kind', v_root.kind),
    'organizations', v_orgs, 'users', v_users);
end $$;
alter function api.organization_directory(text, integer, integer) owner to supabase_admin;
revoke all on function api.organization_directory(text, integer, integer) from public, anon;
grant execute on function api.organization_directory(text, integer, integer) to authenticated;

create or replace function api.search_identity_users(
  p_tenant_ref text, p_query text, p_limit integer default 20
) returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_users jsonb;
        v_query text := nullif(lower(btrim(p_query)), '');
begin
  if not core.can_manage_org(v_actor, p_tenant_ref)
      or not exists(select 1 from core.organizations
        where tenant_ref = p_tenant_ref and kind in ('system', 'enterprise')
          and status = 'active') then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if v_query is null or length(v_query) < 2 or length(v_query) > 120
      or p_limit is null or p_limit < 1 or p_limit > 50 then
    raise exception 'invalid user search';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'email', email)
    order by email), '[]'::jsonb) into v_users
  from (select id, email from auth.users
    where lower(coalesce(email, '')) like '%' || v_query || '%'
    order by email limit p_limit) u;
  return v_users;
end $$;
alter function api.search_identity_users(text, text, integer) owner to supabase_admin;
revoke all on function api.search_identity_users(text, text, integer) from public, anon;
grant execute on function api.search_identity_users(text, text, integer) to authenticated;

create or replace function api.create_child_organization(
  p_parent_ref text, p_tenant_ref text, p_display_name text
) returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_parent_kind text;
begin
  select kind into v_parent_kind from core.organizations
    where tenant_ref = p_parent_ref and status = 'active';
  if v_parent_kind is null or v_parent_kind = 'personal' then
    raise exception 'invalid parent organization';
  end if;
  if not core.can_manage_org(v_actor, p_parent_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  perform core.require_admin_step_up();
  if p_tenant_ref is null or p_tenant_ref !~ '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'
      or p_tenant_ref in ('admin', 're8ch') or p_tenant_ref like 'personal-%'
      or length(p_tenant_ref) > 80 then raise exception 'invalid organization reference'; end if;
  if nullif(btrim(p_display_name), '') is null or length(p_display_name) > 120 then
    raise exception 'invalid organization name';
  end if;
  insert into core.organizations(tenant_ref, display_name, identity_ref, kind, parent_ref)
  values (p_tenant_ref, btrim(p_display_name), 're8ch:org:' || p_tenant_ref,
    'enterprise', p_parent_ref);
  insert into core.organization_members(tenant_ref, user_id, role, status)
  values (p_tenant_ref, v_actor, 'owner', 'active');
  insert into audit.identity_events(actor_id, tenant_ref, event_type, details)
  values (v_actor, p_tenant_ref, 'organization.created',
    jsonb_build_object('parentRef', p_parent_ref));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'parentRef', p_parent_ref);
end $$;
alter function api.create_child_organization(text, text, text) owner to supabase_admin;
revoke all on function api.create_child_organization(text, text, text) from public, anon;
grant execute on function api.create_child_organization(text, text, text) to authenticated;

create or replace function api.move_organization(p_tenant_ref text, p_parent_ref text)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_old_parent text;
        v_kind text; v_parent_kind text;
begin
  perform pg_advisory_xact_lock(hashtext('re8ch:organization-tree'));
  select kind, parent_ref into v_kind, v_old_parent from core.organizations
    where tenant_ref = p_tenant_ref and status = 'active' for update;
  select kind into v_parent_kind from core.organizations
    where tenant_ref = p_parent_ref and status = 'active';
  if v_kind not in ('enterprise', 'personal') or v_parent_kind not in ('system', 'enterprise') then
    raise exception 'invalid organization move';
  end if;
  if v_old_parent = p_parent_ref then
    return jsonb_build_object('tenantRef', p_tenant_ref, 'parentRef', p_parent_ref);
  end if;
  if not core.can_manage_org(v_actor, v_old_parent)
      or not core.can_manage_org(v_actor, p_parent_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  perform core.require_admin_step_up();
  if exists(
    with recursive descendants as (
      select tenant_ref, 0 depth from core.organizations where tenant_ref = p_tenant_ref
      union all
      select o.tenant_ref, d.depth + 1 from core.organizations o
        join descendants d on o.parent_ref = d.tenant_ref where d.depth < 50
    ) select 1 from descendants where tenant_ref = p_parent_ref
  ) then raise exception 'organization cycle'; end if;
  update core.organizations set parent_ref = p_parent_ref, updated_at = now()
    where tenant_ref = p_tenant_ref;
  insert into audit.identity_events(actor_id, tenant_ref, event_type, details)
  values (v_actor, p_tenant_ref, 'organization.moved',
    jsonb_build_object('oldParentRef', v_old_parent, 'newParentRef', p_parent_ref));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'parentRef', p_parent_ref);
end $$;
alter function api.move_organization(text, text) owner to supabase_admin;
revoke all on function api.move_organization(text, text) from public, anon;
grant execute on function api.move_organization(text, text) to authenticated;

create or replace function api.rename_organization(p_tenant_ref text, p_display_name text)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_kind text; v_owner uuid;
        v_old_name text;
begin
  select kind, personal_owner_id, display_name into v_kind, v_owner, v_old_name
    from core.organizations where tenant_ref = p_tenant_ref and status = 'active';
  if v_kind is null or v_kind = 'system' then raise exception 'organization not found'; end if;
  if not core.can_manage_org(v_actor, p_tenant_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if v_kind <> 'personal' or v_owner is distinct from v_actor then
    perform core.require_admin_step_up();
  end if;
  if nullif(btrim(p_display_name), '') is null or length(p_display_name) > 120 then
    raise exception 'invalid organization name';
  end if;
  update core.organizations set display_name = btrim(p_display_name), updated_at = now()
    where tenant_ref = p_tenant_ref;
  insert into audit.identity_events(actor_id, tenant_ref, event_type, details)
  values (v_actor, p_tenant_ref, 'organization.renamed',
    jsonb_build_object('oldName', v_old_name, 'newName', btrim(p_display_name)));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'displayName', btrim(p_display_name));
end $$;
alter function api.rename_organization(text, text) owner to supabase_admin;
revoke all on function api.rename_organization(text, text) from public, anon;
grant execute on function api.rename_organization(text, text) to authenticated;

create or replace function api.set_organization_member(
  p_tenant_ref text, p_user_id uuid, p_role text, p_permissions jsonb default null
) returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_kind text;
        v_permissions jsonb; v_old_role text;
begin
  if not core.can_manage_org(v_actor, p_tenant_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  select kind into v_kind from core.organizations
    where tenant_ref = p_tenant_ref and status = 'active';
  if v_kind not in ('enterprise', 'system') then
    raise exception 'organization membership is fixed or unavailable';
  end if;
  perform core.require_admin_step_up();
  if p_role not in ('owner', 'admin', 'member', 'billing') then
    raise exception 'invalid role';
  end if;
  if p_role = 'owner' and not core.can_manage_org(v_actor, p_tenant_ref, true) then
    raise exception 'only an owner can assign owner role' using errcode = '42501';
  end if;
  if not exists(select 1 from auth.users where id = p_user_id) then
    raise exception 'user not found';
  end if;
  perform pg_advisory_xact_lock(hashtext('re8ch:members:' || p_tenant_ref));
  select role into v_old_role from core.organization_members
    where tenant_ref = p_tenant_ref and user_id = p_user_id and status = 'active';
  if v_old_role = 'owner' and p_role <> 'owner'
    and (select count(*) from core.organization_members
         where tenant_ref = p_tenant_ref and role = 'owner' and status = 'active') <= 1 then
    raise exception 'last owner cannot be removed';
  end if;
  select coalesce(p_permissions, m.permissions, '[]'::jsonb) into v_permissions
    from core.organization_members m
    where m.tenant_ref = p_tenant_ref and m.user_id = p_user_id;
  v_permissions := coalesce(v_permissions, p_permissions, '[]'::jsonb);
  if jsonb_typeof(v_permissions) <> 'array' or jsonb_array_length(v_permissions) > 100
      or exists(select 1 from jsonb_array_elements(v_permissions) g
        where jsonb_typeof(g) <> 'object'
          or coalesce(g->>'role','') not in ('owner','admin','operator','viewer','billing')
          or coalesce(g->>'scopeType','') not in ('tenant','project','resource')
          or nullif(g->>'scopeRef','') is null) then
    raise exception 'invalid permissions';
  end if;
  if not core.can_manage_org(v_actor, p_tenant_ref, true)
     and exists(select 1 from jsonb_array_elements(v_permissions) g
       where g->>'role' = 'owner') then
    raise exception 'only an owner can assign owner permissions';
  end if;
  insert into core.organization_members(tenant_ref, user_id, role, status,
                                        permissions, invited_by)
  values (p_tenant_ref, p_user_id, p_role, 'active', v_permissions, v_actor)
  on conflict (tenant_ref, user_id) do update set role = excluded.role,
    status = excluded.status, permissions = excluded.permissions,
    invited_by = excluded.invited_by, updated_at = now();
  insert into audit.identity_events(actor_id, tenant_ref, event_type, subject_id, details)
  values (v_actor, p_tenant_ref, 'organization.member_set', p_user_id,
    jsonb_build_object('role', p_role, 'previousRole', v_old_role));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'userId', p_user_id,
                            'role', p_role, 'permissions', v_permissions);
end $$;
alter function api.set_organization_member(text, uuid, text, jsonb) owner to supabase_admin;

create or replace function api.remove_organization_member(p_tenant_ref text, p_user_id uuid)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_kind text; v_role text;
begin
  if not core.can_manage_org(v_actor, p_tenant_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  select kind into v_kind from core.organizations
    where tenant_ref = p_tenant_ref and status = 'active';
  if v_kind not in ('enterprise', 'system') then
    raise exception 'personal membership cannot be removed';
  end if;
  perform core.require_admin_step_up();
  perform pg_advisory_xact_lock(hashtext('re8ch:members:' || p_tenant_ref));
  select role into v_role from core.organization_members
    where tenant_ref = p_tenant_ref and user_id = p_user_id and status = 'active';
  if v_role is null then raise exception 'active membership not found'; end if;
  if v_role = 'owner' and (select count(*) from core.organization_members
    where tenant_ref = p_tenant_ref and role = 'owner' and status = 'active') <= 1 then
    raise exception 'last owner cannot be removed';
  end if;
  update core.organization_members set status = 'suspended', updated_at = now()
    where tenant_ref = p_tenant_ref and user_id = p_user_id;
  insert into audit.identity_events(actor_id, tenant_ref, event_type, subject_id, details)
  values (v_actor, p_tenant_ref, 'organization.member_removed', p_user_id,
    jsonb_build_object('previousRole', v_role));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'userId', p_user_id,
                            'status', 'suspended');
end $$;
alter function api.remove_organization_member(text, uuid) owner to supabase_admin;
revoke all on function api.remove_organization_member(text, uuid) from public, anon;
grant execute on function api.remove_organization_member(text, uuid) to authenticated;

create or replace function api.archive_organization(p_tenant_ref text)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_kind text;
begin
  perform pg_advisory_xact_lock(hashtext('re8ch:organization-tree'));
  select kind into v_kind from core.organizations
    where tenant_ref = p_tenant_ref and status = 'active' for update;
  if v_kind <> 'enterprise' then raise exception 'only enterprise organizations can be archived'; end if;
  if not core.can_manage_org(v_actor, p_tenant_ref, true) then
    raise exception 'owner permission required' using errcode = '42501';
  end if;
  perform core.require_admin_step_up();
  if exists(select 1 from core.organizations
    where parent_ref = p_tenant_ref and status = 'active') then
    raise exception 'move or archive child organizations first';
  end if;
  update core.organizations set status = 'suspended', updated_at = now()
    where tenant_ref = p_tenant_ref;
  update core.organization_members set status = 'suspended', updated_at = now()
    where tenant_ref = p_tenant_ref and status = 'active';
  insert into audit.identity_events(actor_id, tenant_ref, event_type, details)
  values (v_actor, p_tenant_ref, 'organization.archived', '{}'::jsonb);
  return jsonb_build_object('tenantRef', p_tenant_ref, 'status', 'suspended');
end $$;
alter function api.archive_organization(text) owner to supabase_admin;
revoke all on function api.archive_organization(text) from public, anon;
grant execute on function api.archive_organization(text) to authenticated;

commit;
