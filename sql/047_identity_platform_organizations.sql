-- Platform sessions reuse the established organization functions and invariants.
-- A session grant is not an organization membership: only this authenticated
-- login can use it, and it disappears with the actual GoTrue session.
begin;
create or replace function core.has_platform_session(p_user_id uuid)
returns boolean language sql stable security definer
set search_path=pg_catalog,pg_temp as $$
 select p_user_id=api.current_user_id() and auth.platform_session_active() and exists(
  select 1 from core.platform_session_entitlements g
  where g.user_id=p_user_id and g.allowed
   and g.session_id::text=coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'session_id',''))
$$;
alter function core.has_platform_session(uuid) owner to supabase_admin;
revoke all on function core.has_platform_session(uuid) from public,anon,authenticated;

-- Keep the existing UI's step-up rule for sessions without a platform grant.
create or replace function core.require_admin_step_up()
returns void language plpgsql stable security definer
set search_path=pg_catalog,pg_temp as $$
begin
 if core.has_platform_session(api.current_user_id()) then return;end if;
 if coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'aal','')<>'aal2' then
  raise exception 'verify your authenticator before this admin action' using errcode='42501';
 end if;
end $$;
alter function core.require_admin_step_up() owner to supabase_admin;
revoke all on function core.require_admin_step_up() from public,anon,authenticated;

create or replace function core.can_manage_org(p_user_id uuid,p_tenant_ref text,p_owner_only boolean default false)
returns boolean language sql stable security definer
set search_path=pg_catalog,pg_temp as $$
 with recursive ancestors(tenant_ref,parent_ref,depth) as (
  select tenant_ref,parent_ref,0 from core.organizations where tenant_ref=p_tenant_ref and status='active'
  union all
  select p.tenant_ref,p.parent_ref,a.depth+1 from core.organizations p join ancestors a on p.tenant_ref=a.parent_ref
   where p.status='active' and a.depth<50)
 select (core.has_platform_session(p_user_id) and exists(select 1 from ancestors)) or exists(
  select 1 from ancestors a join core.organization_members m on m.tenant_ref=a.tenant_ref
  where m.user_id=p_user_id and m.status='active' and (m.role='owner' or (not p_owner_only and m.role='admin')))
$$;
alter function core.can_manage_org(uuid,text,boolean) owner to supabase_admin;
revoke all on function core.can_manage_org(uuid,text,boolean) from public,anon,authenticated;

create or replace function api.platform_organization_get(p_tenant_ref text)
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,pg_temp as $$
declare v_org core.organizations;
begin
 if not core.has_platform_session(api.current_user_id()) then raise exception 'platform session required' using errcode='42501';end if;
 select * into v_org from core.organizations where tenant_ref=p_tenant_ref;
 if not found then raise exception 'organization not found' using errcode='P0002';end if;
 return jsonb_build_object('tenantRef',v_org.tenant_ref,'displayName',v_org.display_name,'parentRef',v_org.parent_ref,'kind',v_org.kind,'status',v_org.status);
end $$;
alter function api.platform_organization_get(text) owner to supabase_admin;
revoke all on function api.platform_organization_get(text) from public,anon;
grant execute on function api.platform_organization_get(text) to authenticated;

create or replace function api.platform_organization_members(p_tenant_ref text,p_limit integer default 100,p_offset integer default 0)
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,pg_temp as $$
declare v_result jsonb;
begin
 perform api.platform_organization_get(p_tenant_ref);
 if p_limit is null or p_limit<1 or p_limit>250 or p_offset is null or p_offset<0 then raise exception 'invalid pagination';end if;
 select coalesce(jsonb_agg(to_jsonb(m)),'[]'::jsonb) into v_result from (
  select user_id as "userId",role,status,created_at as "createdAt",updated_at as "updatedAt"
  from core.organization_members where tenant_ref=p_tenant_ref order by created_at,user_id limit p_limit offset p_offset) m;
 return jsonb_build_object('tenantRef',p_tenant_ref,'members',v_result);
end $$;
alter function api.platform_organization_members(text,integer,integer) owner to supabase_admin;
revoke all on function api.platform_organization_members(text,integer,integer) from public,anon;
grant execute on function api.platform_organization_members(text,integer,integer) to authenticated;
commit;
notify pgrst,'reload schema';
