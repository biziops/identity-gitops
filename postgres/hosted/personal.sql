create function api.ensure_personal_organization() returns text
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid := api.current_user_id();
 ref text := 'personal-' || actor::text;
begin
 if actor is null then
   raise insufficient_privilege using message='Active Supabase user session required';
 end if;
 insert into core.organizations(tenant_ref,display_name,identity_ref)
 values(ref,'Personal','biziops:personal:' || actor::text)
 on conflict (tenant_ref) do nothing;
 if found then
   insert into core.organization_members(tenant_ref,user_id,role) values(ref,actor,'owner');
 elsif not exists (
   select from core.organizations o join core.organization_members m using(tenant_ref)
   where o.tenant_ref=ref and o.identity_ref='biziops:personal:' || actor::text
   and o.status='active' and m.status='active' and m.user_id=actor and m.role='owner'
 ) then
   raise insufficient_privilege using message='Personal organization unavailable';
 end if;
 return ref;
end $$;
revoke all on function api.ensure_personal_organization() from public,anon,authenticated;
grant execute on function api.ensure_personal_organization() to authenticated;
notify pgrst, 'reload schema';
