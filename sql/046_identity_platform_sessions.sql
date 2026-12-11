-- Persist one platform entitlement decision per verified GoTrue login session.
-- Token refresh preserves session_id; a new login is evaluated independently.
begin;
create table if not exists core.platform_session_entitlements (
  session_id uuid primary key references auth.sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  allowed boolean not null,
  decided_at timestamptz not null default now()
);
alter table core.platform_session_entitlements owner to supabase_admin;
alter table core.platform_session_entitlements enable row level security;
revoke all on core.platform_session_entitlements from public, anon, authenticated;

create or replace function api.platform_session_entitlement()
returns jsonb language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id(); v_session uuid; v_allowed boolean;
begin
  v_session := nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb
    ->> 'session_id', '')::uuid;
  if v_user is null or v_session is null then
    raise exception 'authenticated login session required' using errcode = '28000';
  end if;
  -- No cached grant outlives logout, revocation, expiry, or its actual owner.
  if not auth.platform_session_active() then
    raise exception 'session is no longer active' using errcode = '28000';
  end if;
  select allowed into v_allowed from core.platform_session_entitlements
    where session_id = v_session and user_id = v_user;
  if not found then
    -- Concurrent replicas must not evaluate and overwrite different decisions.
    perform pg_advisory_xact_lock(hashtextextended('platform-session:' || v_session::text, 0));
    select allowed into v_allowed from core.platform_session_entitlements
      where session_id = v_session and user_id = v_user;
    if not found then
      v_allowed := core.is_platform_admin(v_user);
      insert into core.platform_session_entitlements(session_id, user_id, allowed)
        values(v_session, v_user, v_allowed);
    end if;
  end if;
  return jsonb_build_object('sessionId', v_session, 'subject', v_user, 'platformAdmin', v_allowed);
end $$;
alter function api.platform_session_entitlement() owner to supabase_admin;
revoke all on function api.platform_session_entitlement() from public, anon;
grant execute on function api.platform_session_entitlement() to authenticated;
commit;
notify pgrst, 'reload schema';
