-- Child organization management is inherited from the parent. Creating a
-- child must not duplicate the creator's direct membership at every level.
begin;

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
  insert into audit.identity_events(actor_id, tenant_ref, event_type, details)
  values (v_actor, p_tenant_ref, 'organization.created',
    jsonb_build_object('parentRef', p_parent_ref));
  return jsonb_build_object('tenantRef', p_tenant_ref, 'parentRef', p_parent_ref);
end $$;
alter function api.create_child_organization(text, text, text) owner to supabase_admin;
revoke all on function api.create_child_organization(text, text, text) from public, anon;
grant execute on function api.create_child_organization(text, text, text) to authenticated;

-- Only suspend untouched owner rows created by the previous child-creation
-- function. Keep every explicit grant and every changed or moved organization.
update core.organization_members m
  set status = 'suspended', updated_at = now()
from core.organizations o
where m.tenant_ref = o.tenant_ref
  and o.kind = 'enterprise' and o.parent_ref is not null and o.status = 'active'
  and m.role = 'owner' and m.status = 'active'
  and m.membership_source = 'manual' and m.invited_by is null
  and m.created_at = o.created_at and m.updated_at = m.created_at
  and o.updated_at = o.created_at
  and exists (select 1 from audit.identity_events e
    where e.tenant_ref = o.tenant_ref and e.actor_id = m.user_id
      and e.event_type = 'organization.created')
  and core.can_manage_org(m.user_id, o.parent_ref, true);

commit;
