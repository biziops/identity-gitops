begin;

-- A node is a personal computer. Its owner approves it with a short code, and its own
-- Ed25519 key then proves each login. The token names the node and nothing else: it is
-- not a platform session and carries no role.
create table core.node_devices (
 node_id uuid primary key default gen_random_uuid(),
 public_key text not null unique check(public_key ~ '^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$'),
 name text not null check(length(name) between 1 and 60 and name !~ '[[:cntrl:]]' and btrim(name)<>''),
 platform text not null check(platform in ('macos','linux')),
 user_code text unique, code_deadline timestamptz not null,
 subject_id uuid references auth.users(id), tenant_ref text, member_generation timestamptz,
 approved_at timestamptz, valid_until timestamptz, revoked_at timestamptz,
 challenge text, challenge_deadline timestamptz, token_hash text unique, expires_at timestamptz,
 check((approved_at is null)=(subject_id is null) and (approved_at is null)=(tenant_ref is null)
  and (approved_at is null)=(member_generation is null) and (approved_at is null)=(valid_until is null))
);
create index node_devices_owner on core.node_devices(subject_id) where revoked_at is null;
alter table core.node_devices owner to supabase_admin;
revoke all on core.node_devices from public,anon,authenticated,service_role;

-- Every login and token check passes through the current membership.
create view core.live_node_devices as
 select d.* from core.node_devices d
 join auth.users u on u.id=d.subject_id and u.deleted_at is null
 join core.organizations o on o.tenant_ref=d.tenant_ref and o.status='active'
 join core.organization_members m on m.user_id=d.subject_id and m.tenant_ref=d.tenant_ref
  and m.status='active' and m.updated_at=d.member_generation
 where d.approved_at is not null and d.revoked_at is null and d.valid_until>clock_timestamp();
alter view core.live_node_devices owner to supabase_admin;
revoke all on core.live_node_devices from public,anon,authenticated,service_role;

create function api.node_key_request(p_public text,p_name text,p_platform text)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 letters constant text:='BCDFGHJKLMNPQRST'; -- 16 consonants: one per hex digit, no lookalikes
 code text;
 made core.node_devices;
begin
 delete from core.node_devices where approved_at is null and code_deadline<clock_timestamp();
 -- Callers are anonymous, so bound how many requests can wait at once.
 if (select count(*) from core.node_devices where approved_at is null)>=500 then
  raise exception 'too many pending nodes' using errcode='54000';
 end if;
 code:=translate(encode(substring(uuid_send(gen_random_uuid()) from 1 for 4),'hex'),'0123456789abcdef',letters);
 insert into core.node_devices(public_key,name,platform,user_code,code_deadline)
  values(p_public,btrim(p_name),p_platform,code,clock_timestamp()+interval '10 minutes') returning * into made;
 return jsonb_build_object('nodeId',made.node_id,'userCode',made.user_code,'expiresAt',made.code_deadline);
end $$;

-- The owner first reads what asks for access, then approves it for one organization.
create function api.node_key_review(p_tenant text,p_code text,p_approve boolean)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();
 claims jsonb:=nullif(current_setting('request.jwt.claims',true),'')::jsonb;
 generation timestamptz;
 found_node core.node_devices;
begin
 if actor is null or claims->>'role' is distinct from 'authenticated' or claims->>'sub' is distinct from actor::text
 or auth.platform_session_active() is not true then
  raise exception 'verified user session required' using errcode='42501';
 end if;
 select m.updated_at into generation from core.organization_members m
 join core.organizations o on o.tenant_ref=m.tenant_ref and o.status='active'
 where m.user_id=actor and m.tenant_ref=p_tenant and m.status='active';
 -- The control organization never lends its membership to a personal computer.
 if generation is null or p_tenant='admin' then
  raise exception 'active membership required' using errcode='42501';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,121));
 select * into found_node from core.node_devices
 where user_code=p_code and approved_at is null and revoked_at is null and code_deadline>clock_timestamp() for update;
 if not found then raise exception 'code unavailable' using errcode='P0002'; end if;
 if p_approve is true then
  if (select count(*) from core.node_devices where subject_id=actor and revoked_at is null and valid_until>clock_timestamp())>=10 then
   raise exception 'node limit reached' using errcode='54000';
  end if;
  update core.node_devices set subject_id=actor,tenant_ref=p_tenant,member_generation=generation,
   approved_at=clock_timestamp(),valid_until=clock_timestamp()+interval '30 days',user_code=null
  where node_id=found_node.node_id;
 end if;
 return jsonb_build_object('nodeId',found_node.node_id,'name',found_node.name,'platform',found_node.platform,
  'state',case when p_approve is true then 'approved' else 'pending' end);
end $$;

create function api.node_key_revoke(p_node uuid)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();
 claims jsonb:=nullif(current_setting('request.jwt.claims',true),'')::jsonb;
begin
 if actor is null or claims->>'role' is distinct from 'authenticated' or claims->>'sub' is distinct from actor::text
 or auth.platform_session_active() is not true then
  raise exception 'verified user session required' using errcode='42501';
 end if;
 update core.node_devices set revoked_at=coalesce(revoked_at,clock_timestamp()),challenge=null,token_hash=null,expires_at=null
 where node_id=p_node and subject_id=actor;
 if not found then raise exception 'node unavailable' using errcode='42501'; end if;
 return jsonb_build_object('nodeId',p_node,'state','revoked');
end $$;

create function api.node_key_challenge(p_node uuid)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare value text;
begin
 -- A second caller gets the same challenge, so nobody can cancel the owner's login.
 update core.node_devices d set
  challenge=case when d.challenge is not null and d.challenge_deadline>clock_timestamp() then d.challenge
   else concat('userhub:node:v1:',d.node_id,':',gen_random_uuid()) end,
  challenge_deadline=case when d.challenge is not null and d.challenge_deadline>clock_timestamp() then d.challenge_deadline
   else clock_timestamp()+interval '60 seconds' end
 where d.node_id=p_node and exists(select from core.live_node_devices where node_id=p_node) returning challenge into value;
 if value is not null then return jsonb_build_object('state','approved','challenge',value); end if;
 if exists(select from core.node_devices where node_id=p_node and approved_at is null and code_deadline>clock_timestamp()) then
  return jsonb_build_object('state','pending');
 end if;
 -- Distinguish a paused membership, which can recover, from a node that must pair again.
 if exists(select from core.node_devices where node_id=p_node and approved_at is not null and revoked_at is null and valid_until>clock_timestamp()) then
  return jsonb_build_object('state','suspended');
 end if;
 return jsonb_build_object('state','gone');
end $$;

create function api.node_key_lookup(p_node uuid,p_challenge text)
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select jsonb_build_object('publicKey',public_key) from core.live_node_devices
 where node_id=p_node and challenge=p_challenge and challenge_deadline>clock_timestamp()
$$;

-- A node in use stays enrolled; one that is silent for 30 days must pair again.
create function api.node_key_exchange(p_node uuid,p_challenge text,p_public text,p_hash text)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 update core.node_devices d set challenge=null,challenge_deadline=null,token_hash=p_hash,
  expires_at=clock_timestamp()+interval '1 hour',valid_until=clock_timestamp()+interval '30 days'
 where d.node_id=p_node and d.public_key=p_public and d.challenge=p_challenge and d.challenge_deadline>clock_timestamp()
  and p_hash ~ '^[a-f0-9]{64}$' and exists(select from core.live_node_devices where node_id=p_node)
 returning jsonb_build_object('expiresAt',expires_at)
$$;

create function api.node_key_identity(p_hash text)
returns jsonb language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select jsonb_build_object('nodeId',node_id,'userId',subject_id,'organizationRef',tenant_ref,'name',name,'platform',platform,
  'audience','8i-node','scope','node:tasks','expiresAt',expires_at)
 from core.live_node_devices where token_hash=p_hash and expires_at>clock_timestamp()
$$;

create function api.node_key_leave(p_hash text)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 update core.node_devices set revoked_at=clock_timestamp(),challenge=null,token_hash=null,expires_at=null
 where token_hash=p_hash and expires_at>clock_timestamp() and revoked_at is null
 returning jsonb_build_object('nodeId',node_id,'state','revoked')
$$;

do $$
declare f text;
begin
 foreach f in array array['node_key_request(text,text,text)','node_key_challenge(uuid)','node_key_lookup(uuid,text)',
  'node_key_exchange(uuid,text,text,text)','node_key_identity(text)','node_key_leave(text)',
  'node_key_review(text,text,boolean)','node_key_revoke(uuid)'] loop
  execute format('alter function api.%s owner to supabase_admin',f);
  execute format('revoke all on function api.%s from public,anon,authenticated,service_role',f);
  execute format('grant execute on function api.%s to %I',f,case when f like 'node_key_rev%' then 'authenticated' else 'service_role' end);
 end loop;
end $$;
notify pgrst, 'reload schema';
commit;
