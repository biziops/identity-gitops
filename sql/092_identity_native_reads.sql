-- Preserve the MCP and PostgREST contracts. Never send an unscoped balance
-- request across the database boundary.
begin;
set local lock_timeout='3s';
create or replace function api.credits_wallets() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare actor uuid:=api.current_user_id(); active_org text;
begin
 if not exists(select from auth.users where id=actor and deleted_at is null) then
  return jsonb_build_object('wallets','[]'::jsonb);
 end if;
 select a.tenant_ref into active_org from core.user_active_organizations a
 where a.user_id=actor and core.can_access_tenant_resources(actor,a.tenant_ref);
 return (select jsonb_build_object('wallets',coalesce(jsonb_agg(jsonb_build_object(
  'id',w.id,'ownerKind',w.owner_kind,'ownerRef',w.owner_ref,'unit',w.unit,'balance',w.balance)
  order by w.owner_kind,w.unit,w.id),'[]'::jsonb))
 from biziops_billing_projection.wallet_positions w
 where (w.owner_kind='personal' and w.owner_ref=actor::text)
    or (w.owner_kind='organization' and w.owner_ref=active_org));
end $$;

-- Signup already provisions the personal membership. A normal context lookup
-- must also work in a read-only transaction. Never reactivate a suspended seat.
create or replace function api.my_tenant_runtime_contexts()
returns table(tenant_ref text, tenant_role text, tenant_kind text, display_name text, parent_ref text, is_active boolean)
language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare actor uuid:=api.current_user_id(); selected text;
begin
 if actor is null then raise exception 'authenticated user required' using errcode='28000';end if;
 if not exists(select from auth.users where id=actor and deleted_at is null) then return;end if;
 select a.tenant_ref into selected from core.user_active_organizations a
 where a.user_id=actor and core.can_access_tenant_resources(actor,a.tenant_ref);
 if selected is null then
  -- Serialize the one-time fallback with explicit selection. Re-read after locking.
  perform pg_advisory_xact_lock(hashtextextended('active-organization:'||actor::text,0));
  select a.tenant_ref into selected from core.user_active_organizations a
  where a.user_id=actor and core.can_access_tenant_resources(actor,a.tenant_ref);
  if selected is null then
   select o.tenant_ref into selected from core.organizations o
   join core.organization_members m on m.tenant_ref=o.tenant_ref
   where o.kind='personal' and o.personal_owner_id=actor and m.user_id=actor
     and m.role='owner' and m.status='active' and o.status='active'
   order by o.created_at,o.tenant_ref limit 1;
   if selected is not null then
    insert into core.user_active_organizations(user_id,tenant_ref,updated_at)
    values(actor,selected,now()) on conflict(user_id) do update
    set tenant_ref=excluded.tenant_ref,updated_at=excluded.updated_at;
   end if;
  end if;
 end if;
 return query select m.tenant_ref,
  case m.role when 'owner' then 'admin' when 'admin' then 'admin' when 'member' then 'operator' when 'viewer' then 'viewer' end,
  o.kind,o.display_name,o.parent_ref,coalesce(m.tenant_ref=selected,false)
 from core.organization_members m join core.organizations o on o.tenant_ref=m.tenant_ref
 where m.user_id=actor and m.status='active' and o.status='active'
  and m.role in ('owner','admin','member','viewer')
 order by (m.tenant_ref=selected) desc,(o.kind='personal') desc,m.tenant_ref;
end $$;
revoke all on function api.credits_wallets(),api.my_tenant_runtime_contexts() from public,anon,service_role;
grant execute on function api.credits_wallets(),api.my_tenant_runtime_contexts() to authenticated;
notify pgrst,'reload schema';
commit;
