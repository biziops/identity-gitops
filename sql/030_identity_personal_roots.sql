-- Personal is an independent organization until explicitly assigned to an enterprise.
-- Platform administration is a grant on admin, not a parent edge from every account.
begin;

update core.organizations set parent_ref = null, updated_at = now()
where kind = 'personal' and parent_ref = 'admin' and status = 'active';

alter table core.organization_members
  add column membership_source text not null default 'manual'
    check (membership_source in ('manual', 'personal_parent'));

create or replace function core.ensure_personal_organization(p_user_id uuid)
returns void language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_ref text := 'personal-' || p_user_id::text;
begin
  insert into core.organizations(tenant_ref, display_name, identity_ref,
                                 kind, parent_ref, personal_owner_id)
  values (v_ref, 'Personal', 're8ch:personal:' || p_user_id::text,
          'personal', null, p_user_id)
  on conflict (tenant_ref) do nothing;
  insert into core.organization_members(tenant_ref, user_id, role, status)
  values (v_ref, p_user_id, 'owner', 'active')
  on conflict (tenant_ref, user_id) do nothing;
end $$;
alter function core.ensure_personal_organization(uuid) owner to supabase_admin;
revoke all on function core.ensure_personal_organization(uuid) from public, anon, authenticated;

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
    or (core.is_platform_admin(p_user_id) and exists(
      select 1 from core.organizations where tenant_ref = p_tenant_ref and status = 'active'))
$$;
alter function core.can_manage_org(uuid, text, boolean) owner to supabase_admin;
revoke all on function core.can_manage_org(uuid, text, boolean) from public, anon, authenticated;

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
                                        permissions, invited_by, membership_source)
  values (p_tenant_ref, p_user_id, p_role, 'active', v_permissions, v_actor, 'manual')
  on conflict (tenant_ref, user_id) do update set role = excluded.role,
    status = excluded.status, permissions = excluded.permissions,
    invited_by = excluded.invited_by, membership_source = 'manual', updated_at = now();
  insert into audit.identity_events(actor_id, tenant_ref, event_type, subject_id, details)
  values (v_actor, p_tenant_ref, 'organization.member_set', p_user_id,
    jsonb_build_object('role', p_role, 'previousRole', v_old_role));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'userId', p_user_id,
                            'role', p_role, 'permissions', v_permissions);
end $$;
alter function api.set_organization_member(text, uuid, text, jsonb) owner to supabase_admin;
revoke all on function api.set_organization_member(text, uuid, text, jsonb) from public, anon;
grant execute on function api.set_organization_member(text, uuid, text, jsonb) to authenticated;

create or replace function api.organization_directory(
  p_root_ref text, p_limit integer default 100, p_offset integer default 0
) returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_orgs jsonb; v_users jsonb;
        v_root core.organizations; v_global boolean;
begin
  if p_limit is null or p_limit < 1 or p_limit > 250 or p_offset is null or p_offset < 0 then
    raise exception 'invalid pagination';
  end if;
  select * into v_root from core.organizations where tenant_ref = p_root_ref and status = 'active';
  if not found then raise exception 'organization not found'; end if;
  if not core.can_manage_org(v_actor, p_root_ref) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  v_global := p_root_ref = 'admin' and core.is_platform_admin(v_actor);
  with recursive descendants as (
    select o.*, 0 depth from core.organizations o where o.tenant_ref = p_root_ref
    union all
    select o.*, d.depth + 1 from core.organizations o
      join descendants d on o.parent_ref = d.tenant_ref
      where o.status = 'active' and d.depth < 50
  ), visible as (
    select * from descendants where depth > 0
    union all
    select o.*, 0 depth from core.organizations o
      where v_global and o.kind = 'personal' and o.parent_ref is null
        and o.status = 'active'
  ), page as (
    select * from visible order by depth, created_at, tenant_ref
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
    where v_global or exists(select 1 from core.organization_members m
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
        and (v_global or o.tenant_ref = p_root_ref or exists(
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

create or replace function api.move_organization(p_tenant_ref text, p_parent_ref text)
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_old_parent text;
        v_kind text; v_parent_kind text; v_personal_owner uuid;
begin
  perform pg_advisory_xact_lock(hashtext('re8ch:organization-tree'));
  select kind, parent_ref, personal_owner_id into v_kind, v_old_parent, v_personal_owner from core.organizations
    where tenant_ref = p_tenant_ref and status = 'active' for update;
  if p_parent_ref is not null then
    select kind into v_parent_kind from core.organizations
      where tenant_ref = p_parent_ref and status = 'active';
  end if;
  if v_kind is null or v_kind not in ('enterprise', 'personal')
      or (p_parent_ref is null and v_kind <> 'personal')
      or (v_kind = 'personal' and v_parent_kind = 'system')
      or (p_parent_ref is not null and v_parent_kind not in ('system', 'enterprise')) then
    raise exception 'invalid organization move';
  end if;
  if not core.can_manage_org(v_actor, p_tenant_ref)
      or (v_old_parent is not null and not core.can_manage_org(v_actor, v_old_parent))
      or (p_parent_ref is not null and not core.can_manage_org(v_actor, p_parent_ref)) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  perform core.require_admin_step_up();
  if v_old_parent is not distinct from p_parent_ref then
    return jsonb_build_object('tenantRef', p_tenant_ref, 'parentRef', p_parent_ref);
  end if;
  if p_parent_ref is not null and exists(
    with recursive descendants as (
      select tenant_ref, 0 depth from core.organizations where tenant_ref = p_tenant_ref
      union all
      select o.tenant_ref, d.depth + 1 from core.organizations o
        join descendants d on o.parent_ref = d.tenant_ref where d.depth < 50
    ) select 1 from descendants where tenant_ref = p_parent_ref
  ) then raise exception 'organization cycle'; end if;
  if v_kind = 'personal' then
    if v_old_parent is not null then
      perform pg_advisory_xact_lock(hashtext('re8ch:members:' || v_old_parent));
      update core.organization_members set status = 'suspended', updated_at = now()
        where tenant_ref = v_old_parent and user_id = v_personal_owner
          and membership_source = 'personal_parent' and status = 'active';
    end if;
    if p_parent_ref is not null then
      perform pg_advisory_xact_lock(hashtext('re8ch:members:' || p_parent_ref));
      insert into core.organization_members(
        tenant_ref, user_id, role, status, membership_source, invited_by)
      values (p_parent_ref, v_personal_owner, 'member', 'active', 'personal_parent', v_actor)
      on conflict (tenant_ref, user_id) do update set
        role = case when core.organization_members.status = 'active'
          and core.organization_members.membership_source = 'manual'
          then core.organization_members.role else 'member' end,
        permissions = case when core.organization_members.status = 'active'
          and core.organization_members.membership_source = 'manual'
          then core.organization_members.permissions else '[]'::jsonb end,
        membership_source = case when core.organization_members.status = 'active'
          and core.organization_members.membership_source = 'manual'
          then 'manual' else 'personal_parent' end,
        status = 'active', invited_by = v_actor, updated_at = now();
    end if;
  end if;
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

create or replace function api.admin_account_requests()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_items jsonb;
begin
  if not core.is_platform_admin(api.current_user_id()) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'userId', r.user_id,
    'email', u.email, 'type', r.request_type, 'status', r.status,
    'createdAt', r.created_at) order by r.created_at), '[]'::jsonb)
    into v_items from core.account_requests r join auth.users u on u.id = r.user_id
    where r.status in ('pending', 'in_progress');
  return v_items;
end $$;
alter function api.admin_account_requests() owner to supabase_admin;
revoke all on function api.admin_account_requests() from public, anon;
grant execute on function api.admin_account_requests() to authenticated;

commit;
