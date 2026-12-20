begin;
-- Enrollment is private, by reviewed public-key inventory only. No self-enrollment.
create table core.agent_device_keys (
 key_id uuid primary key default gen_random_uuid(),
 subject_id uuid not null references auth.users(id),
 runtime_uid uuid not null,
 public_key text unique not null check(public_key ~ '^[A-Za-z0-9_-]{43}$'),
 member_generation timestamptz not null,
 valid_until timestamptz not null,
 revoked_at timestamptz,
 challenge text, deadline timestamptz, token_hash text unique, expires_at timestamptz
);
create unique index agent_device_owner on core.agent_device_keys(subject_id) where revoked_at is null;
create unique index agent_device_runtime on core.agent_device_keys(runtime_uid) where revoked_at is null;
alter table core.agent_device_keys owner to supabase_admin;
revoke all on core.agent_device_keys from public,anon,authenticated,service_role;

-- Rotate by revoking and inserting a fresh key, never by moving live tokens.
create function core.agent_key_guard() returns trigger language plpgsql set search_path=pg_catalog,pg_temp as $$
begin
 if old.revoked_at is not null or
    (new.key_id,new.subject_id,new.runtime_uid,new.public_key,new.member_generation,new.valid_until)
    is distinct from
    (old.key_id,old.subject_id,old.runtime_uid,old.public_key,old.member_generation,old.valid_until)
 then raise exception 'immutable enrollment'; end if;
 return new;
end $$;
alter function core.agent_key_guard() owner to supabase_admin;
revoke all on function core.agent_key_guard() from public,anon,authenticated,service_role;
create trigger guard_agent_key before update on core.agent_device_keys
 for each row execute function core.agent_key_guard();

create view core.live_agent_device_keys as
 select k.* from core.agent_device_keys k
 join auth.users u on u.id=k.subject_id and u.deleted_at is null and u.email_confirmed_at is not null
 join core.organization_members m on m.user_id=k.subject_id and m.tenant_ref='re8ch'
  and m.status='active' and m.updated_at=k.member_generation
 where k.revoked_at is null and k.valid_until>clock_timestamp()
 and not exists(select from core.organization_members where user_id=k.subject_id and tenant_ref='admin' and status='active')
 and not exists(select from core.managed_admin_agent_targets where user_id=k.subject_id);
alter view core.live_agent_device_keys owner to supabase_admin;
revoke all on core.live_agent_device_keys from public,anon,authenticated,service_role;

create function api.agent_key_challenge(p_key uuid)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 update core.agent_device_keys k set
 challenge=case when k.deadline>clock_timestamp() then k.challenge else
  concat('userhub:centurion:re8ch:v1:',k.key_id,':',k.subject_id,':',k.runtime_uid,':',gen_random_uuid()) end,
 deadline=case when k.deadline>clock_timestamp() then k.deadline else clock_timestamp()+interval '60 seconds' end
 where k.key_id=p_key and k.revoked_at is null and exists(select from core.live_agent_device_keys where key_id=p_key)
 returning jsonb_build_object('challenge',challenge)
$$;

create function api.agent_key_lookup(p_key uuid,p_challenge text)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 select jsonb_build_object('publicKey',public_key) from core.live_agent_device_keys
 where key_id=p_key and challenge=p_challenge and deadline>clock_timestamp()
$$;

create function api.agent_key_exchange(p_key uuid,p_challenge text,p_public text,p_hash text)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 update core.agent_device_keys k set challenge=null, deadline=null,token_hash=p_hash,
 expires_at=least(valid_until,clock_timestamp()+interval '5 minutes')
 where k.key_id=p_key and k.revoked_at is null and k.public_key=p_public and k.challenge=p_challenge
 and k.deadline>clock_timestamp() and p_hash ~ '^[a-f0-9]{64}$'
 and exists(select from core.live_agent_device_keys where key_id=p_key)
 returning jsonb_build_object('expiresAt',expires_at)
$$;

create function api.agent_key_identity(p_hash text)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 select jsonb_build_object('userId',subject_id,'runtimeUID',runtime_uid,'organizationRef','re8ch',
  'audience','centurion','scope','agent:identity','expiresAt',expires_at)
 from core.live_agent_device_keys where token_hash=p_hash and expires_at>clock_timestamp()
$$;
alter function api.agent_key_challenge(uuid) owner to supabase_admin;
alter function api.agent_key_lookup(uuid,text) owner to supabase_admin;
alter function api.agent_key_exchange(uuid,text,text,text) owner to supabase_admin;
alter function api.agent_key_identity(text) owner to supabase_admin;
revoke all on function api.agent_key_challenge(uuid),api.agent_key_lookup(uuid,text),
 api.agent_key_exchange(uuid,text,text,text),api.agent_key_identity(text) from public,anon,authenticated;
grant execute on function api.agent_key_challenge(uuid),api.agent_key_lookup(uuid,text),
 api.agent_key_exchange(uuid,text,text,text),api.agent_key_identity(text) to service_role;
commit;
