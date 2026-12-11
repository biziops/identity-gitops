-- Present verified contacts and public handles, never provider-supplied emails
-- as a separately verified email login method.
begin;
alter function api.organization_directory(text, integer, integer) set schema core;
revoke all on function core.organization_directory(text, integer, integer)
  from public, anon, authenticated;

create function api.organization_directory(
  p_root_ref text, p_limit integer default 100, p_offset integer default 0)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_data jsonb; v_users jsonb; v_orgs jsonb;
begin
  v_data := core.organization_directory(p_root_ref, p_limit, p_offset);
  select coalesce(jsonb_agg(
    (u - 'email') || jsonb_build_object(
      'email', c.email, 'username', p.username,
      'displayName', p.display_name, 'avatarObjectKey', p.avatar_object_key)
    order by ord), '[]'::jsonb) into v_users
  from jsonb_array_elements(v_data->'users') with ordinality item(u, ord)
  left join core.user_profiles p on p.user_id = (u->>'id')::uuid
  left join core.verified_contacts c on c.user_id = p.user_id;
  select coalesce(jsonb_agg(
    (o - 'ownerEmail') || jsonb_build_object(
      'ownerEmail', c.email, 'ownerUsername', p.username,
      'ownerDisplayName', p.display_name)
    order by ord), '[]'::jsonb) into v_orgs
  from jsonb_array_elements(v_data->'organizations') with ordinality item(o, ord)
  left join core.user_profiles p on p.user_id = nullif(o->>'ownerId', '')::uuid
  left join core.verified_contacts c on c.user_id = p.user_id;
  return jsonb_set(jsonb_set(v_data, '{users}', v_users), '{organizations}', v_orgs);
end $$;
alter function api.organization_directory(text, integer, integer) owner to supabase_admin;
revoke all on function api.organization_directory(text, integer, integer) from public, anon;
grant execute on function api.organization_directory(text, integer, integer) to authenticated;

create or replace function api.search_identity_users(
  p_tenant_ref text, p_query text, p_limit integer default 20)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_actor uuid := api.current_user_id(); v_query text := nullif(lower(btrim(p_query)), '');
        v_users jsonb;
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
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', q.user_id, 'email', q.email,
    'username', q.username, 'displayName', q.display_name)
    order by q.username), '[]'::jsonb) into v_users
  from (select p.user_id, c.email, p.username, p.display_name
    from core.user_profiles p left join core.verified_contacts c using (user_id)
    where p.username::text like '%' || v_query || '%'
       or lower(coalesce(p.display_name, '')) like '%' || v_query || '%'
       or lower(coalesce(c.email::text, '')) like '%' || v_query || '%'
    order by p.username limit p_limit) q;
  return v_users;
end $$;
alter function api.search_identity_users(text, text, integer) owner to supabase_admin;
revoke all on function api.search_identity_users(text, text, integer) from public, anon;
grant execute on function api.search_identity_users(text, text, integer) to authenticated;

-- Keep the legacy directory endpoint consistent with the verified-contact model.
create or replace function api.admin_directory(
  p_limit integer default 50, p_offset integer default 0, p_query text default null)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_query text := nullif(lower(btrim(p_query)), '');
        v_orgs jsonb; v_users jsonb;
begin
  if not core.is_platform_admin(api.current_user_id()) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100
      or p_offset is null or p_offset < 0 then
    raise exception 'invalid pagination';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'tenantRef', o.tenant_ref, 'displayName', o.display_name,
    'kind', o.kind, 'parentRef', o.parent_ref, 'status', o.status,
    'ownerEmail', c.email, 'ownerUsername', p.username,
    'memberCount', (select count(*) from core.organization_members m
      where m.tenant_ref = o.tenant_ref and m.status = 'active'))
    order by o.created_at, o.tenant_ref), '[]'::jsonb) into v_orgs
  from (select * from core.organizations o where o.parent_ref = 'admin'
    and (v_query is null or lower(o.display_name) like '%' || v_query || '%'
      or lower(o.tenant_ref) like '%' || v_query || '%'
      or exists(select 1 from core.user_profiles owner
        left join core.verified_contacts contact using (user_id)
        where owner.user_id = o.personal_owner_id and
          (owner.username::text like '%' || v_query || '%'
           or lower(coalesce(owner.display_name, '')) like '%' || v_query || '%'
           or lower(coalesce(contact.email::text, '')) like '%' || v_query || '%')))
    order by o.created_at, o.tenant_ref limit p_limit offset p_offset) o
  left join core.user_profiles p on p.user_id = o.personal_owner_id
  left join core.verified_contacts c on c.user_id = o.personal_owner_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.user_id, 'email', c.email, 'username', p.username,
    'displayName', p.display_name, 'createdAt', u.created_at,
    'personalOrg', (select o.tenant_ref from core.organizations o
      where o.personal_owner_id = p.user_id and o.kind = 'personal' limit 1),
    'memberships', coalesce((select jsonb_agg(jsonb_build_object(
      'tenantRef', m.tenant_ref, 'displayName', o.display_name,
      'kind', o.kind, 'role', m.role, 'status', m.status)
      order by o.kind, o.display_name)
      from core.organization_members m
      join core.organizations o on o.tenant_ref = m.tenant_ref
      where m.user_id = p.user_id and m.status = 'active'), '[]'::jsonb))
    order by u.created_at, p.user_id), '[]'::jsonb) into v_users
  from (select p.user_id, p.username, p.display_name from core.user_profiles p
    left join core.verified_contacts c using (user_id)
    where v_query is null or p.username::text like '%' || v_query || '%'
      or lower(coalesce(p.display_name, '')) like '%' || v_query || '%'
      or lower(coalesce(c.email::text, '')) like '%' || v_query || '%'
    order by p.created_at, p.user_id limit p_limit offset p_offset) p
  join auth.users u on u.id = p.user_id
  left join core.verified_contacts c on c.user_id = p.user_id;
  return jsonb_build_object('organizations', v_orgs, 'users', v_users);
end $$;
alter function api.admin_directory(integer, integer, text) owner to supabase_admin;
revoke all on function api.admin_directory(integer, integer, text) from public, anon;
grant execute on function api.admin_directory(integer, integer, text) to authenticated;

create or replace function api.admin_account_requests()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, pg_temp as $$
declare v_items jsonb;
begin
  if not core.is_platform_admin(api.current_user_id()) then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'userId', r.user_id,
    'email', c.email, 'username', p.username,
    'type', r.request_type, 'status', r.status,
    'createdAt', r.created_at) order by r.created_at), '[]'::jsonb)
    into v_items from core.account_requests r
    join core.user_profiles p on p.user_id = r.user_id
    left join core.verified_contacts c on c.user_id = r.user_id
    where r.status in ('pending', 'in_progress');
  return v_items;
end $$;
alter function api.admin_account_requests() owner to supabase_admin;
revoke all on function api.admin_account_requests() from public, anon;
grant execute on function api.admin_account_requests() to authenticated;
commit;
