begin;
set local lock_timeout='3s';
set local statement_timeout='20s';

-- Derive the channel from the sealed account. Neither a reference nor a
-- replacement identity can be specified by the caller.
create function api.provision_tenant_agent_channel(p_id uuid)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();
 jwt jsonb:=current_setting('request.jwt.claims',true)::jsonb;
 g core.tenant_agent_grants%rowtype;
 ref text; binding text; created boolean;
begin
 if jwt->>'role' is distinct from 'authenticated' or actor is null
    or jwt->>'sub' is distinct from actor::text or core.has_platform_session(actor) is not true then
   raise exception 'owner session required' using errcode='42501';
 end if;
 select * into g from core.tenant_agent_grants
 where id=p_id and owner_id=actor and tenant_ref='re8ch' and revoked_at is null for update;
 if not found or api.tenant_agent_session_permit(g.id,g.subject_id,g.runtime_uid,g.sandbox_id,g.tenant_ref) is null then
   raise exception 'active tenant permit required' using errcode='42501';
 end if;
 select split_part(target->>'expectedEmail','@',1) into ref
 from core.agent_session_bootstraps where user_id=g.subject_id and actor_id=actor
 and created_at=g.seal_generation and state='sealed' and target->>'loginMethod'='one-time-link'
 and target->>'expectedEmail' ~ '^town-test-(courier|host|scout)@re8ch[.]com$';
 if ref is null then raise exception 'dedicated tenant channel required' using errcode='42501'; end if;
 binding:='tenant-agent:'||encode(sha256(convert_to(jsonb_build_array(g.tenant_ref,g.subject_id,g.runtime_uid,g.sandbox_id)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(ref,103));
 insert into core.agent_identities(agent_ref,tenant_ref,display_name,role_title,public_enabled)
 values(ref,g.tenant_ref,ref,'Tenant Agent',false) on conflict(agent_ref) do nothing;
 created:=found;
 if created then
   insert into core.agent_channels(channel_ref,tenant_ref,display_name,source_kind,source_ref)
   values(ref,g.tenant_ref,ref,'operations',binding);
 elsif not exists (
   select from core.agent_identities i join core.agent_channels c
   on c.channel_ref=i.agent_ref and c.tenant_ref=i.tenant_ref
   where i.agent_ref=ref and i.tenant_ref=g.tenant_ref and c.enabled
   and c.source_kind='operations' and c.source_ref=binding for share of i,c
 ) then raise exception 'channel binding conflict' using errcode='23505'; end if;
 if api.tenant_agent_session_permit(g.id,g.subject_id,g.runtime_uid,g.sandbox_id,g.tenant_ref) is null then
   raise exception 'tenant permit ended' using errcode='42501';
 end if;
 return jsonb_build_object('authorizationId',g.id,'organizationRef',g.tenant_ref,
 'channelRef',ref,'agentRef',ref,'enabled',true);
end $$;
alter function api.provision_tenant_agent_channel(uuid) owner to supabase_admin;
revoke all on function api.provision_tenant_agent_channel(uuid) from public,anon,service_role;
grant execute on function api.provision_tenant_agent_channel(uuid) to authenticated;

create function core.provision_channel_after_grant() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
begin
 if exists(select from core.agent_session_bootstraps where user_id=new.subject_id
    and created_at=new.seal_generation and target->>'loginMethod'='one-time-link'
    and target->>'expectedEmail' ~ '^town-test-(courier|host|scout)@re8ch[.]com$') then
   perform api.provision_tenant_agent_channel(new.id);
 end if;
 return new;
end $$;
alter function core.provision_channel_after_grant() owner to supabase_admin;
revoke all on function core.provision_channel_after_grant() from public,anon,authenticated,service_role;
create trigger dedicated_channel_after_grant after insert on core.tenant_agent_grants
for each row when (new.tenant_ref='re8ch') execute function core.provision_channel_after_grant();

-- Keep the historical Issue URL contract and admit only the dedicated
-- manual mention shape. No enterprise Issue row or source number is copied.
alter table core.agent_channel_tasks drop constraint agent_channel_tasks_source_url_check,
 add constraint agent_channel_tasks_source_url_check check (
 source_url is null or source_url ~ '^https://github.com/[^/]+/[^/]+/(issues|pull)/[0-9]+$' or
 (tenant_ref='re8ch' and channel_ref in ('town-test-courier','town-test-host','town-test-scout') and source_kind='manual'
  and source_number is null and source_repo is not distinct from '8iops/agent-gitops'
  and labels='["executor:managed-cube"]'::jsonb
  and source_url ~ '^https://github[.]com/8iops/agent-gitops/issues/999#issuecomment-[1-9][0-9]{0,18}$'
  and task_ref='mention-'||encode(sha256(convert_to(channel_ref||chr(10)||source_url,'UTF8')),'hex')
  and (claimed_by is null or claimed_by=channel_ref)));
notify pgrst,'reload schema';
commit;
