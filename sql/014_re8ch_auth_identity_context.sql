begin;

-- Migration 010 defines this function with auth.sessions/auth.devices composite
-- arguments. PostgreSQL cannot alter either table's row type while that
-- signature exists, so replace it across the additive column migration.
drop function if exists api.auth_identity_json(auth.users, auth.sessions, auth.devices, text, text[]);

alter table auth.sessions
  add column if not exists auth_methods text[] not null default '{}'::text[],
  add column if not exists assurance_level text,
  add column if not exists identity_context jsonb not null default '{}'::jsonb;

alter table auth.devices
  add column if not exists fleet_device_id text,
  add column if not exists device_trust text;

create index if not exists idx_auth_devices_fleet_device on auth.devices(fleet_device_id) where fleet_device_id is not null;

create or replace function api.auth_identity_json(
  p_user auth.users,
  p_session auth.sessions default null,
  p_device auth.devices default null,
  p_provider text default null,
  p_groups text[] default '{}'
)
returns jsonb
language sql
stable
security definer
set search_path = auth, public, pg_temp
as $$
  select jsonb_build_object(
    'subject', 're8ch:user:' || p_user.id::text,
    'issuer', 'https://api.re8ch.com/auth',
    'email', p_user.email,
    'emailVerified', p_user.email_verified_at is not null,
    'phone', coalesce((
      select regexp_replace(ei.external_subject, '^phone:', '')
      from auth.external_identities ei
      where ei.user_id = p_user.id
        and ei.provider = coalesce(p_provider, p_session.provider, '')
        and ei.external_subject like 'phone:%'
      order by ei.updated_at desc
      limit 1
    ), ''),
    'name', coalesce(p_user.name, ''),
    'avatarUrl', coalesce(p_user.avatar_url, ''),
    'provider', coalesce(p_provider, p_session.provider, ''),
    'groups', coalesce(p_groups, '{}'::text[]),
    'sessionId', case when p_session.id is null then '' else p_session.id::text end,
    'deviceId', case when p_device.id is null then '' else p_device.id::text end,
    'fleetDeviceId', coalesce(p_device.fleet_device_id, ''),
    'deviceTrust', coalesce(p_device.device_trust, ''),
    'amr', coalesce(p_session.auth_methods, '{}'::text[]),
    'acr', coalesce(p_session.assurance_level, ''),
    'expiresAt', p_session.expires_at
  );
$$;

grant execute on function api.auth_identity_json(auth.users, auth.sessions, auth.devices, text, text[]) to auth_app_ro, auth_app_rw;

create or replace function api.auth_create_session_json_context(
  p_user auth.users,
  p_provider text,
  p_service text,
  p_session_token_hash text,
  p_session_expires_at timestamptz,
  p_device_key text,
  p_user_agent text,
  p_ip text,
  p_groups text[] default '{}',
  p_auth_methods text[] default '{}',
  p_assurance_level text default null,
  p_identity_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = auth, public, api, pg_temp
as $$
declare
  v_device auth.devices;
  v_session auth.sessions;
begin
  if nullif(trim(coalesce(p_session_token_hash, '')), '') is null then
    raise exception 'missing session token hash';
  end if;

  v_device := api.auth_touch_device(p_user.id, p_device_key, p_user_agent, p_ip);

  insert into auth.sessions(
    user_id, device_id, provider, service, token_hash, user_agent, ip,
    expires_at, auth_methods, assurance_level, identity_context
  )
  values (
    p_user.id, v_device.id, nullif(trim(coalesce(p_provider, '')), ''),
    coalesce(nullif(trim(coalesce(p_service, '')), ''), 'image'),
    p_session_token_hash, nullif(p_user_agent, ''), nullif(p_ip, ''),
    p_session_expires_at,
    coalesce(p_auth_methods, '{}'::text[]),
    nullif(trim(coalesce(p_assurance_level, '')), ''),
    coalesce(p_identity_context, '{}'::jsonb)
  )
  returning * into v_session;

  insert into auth.login_events(user_id, provider, service, event_type, ip, user_agent, metadata)
  values (
    p_user.id, p_provider, p_service, 'session.create', p_ip, p_user_agent,
    jsonb_build_object(
      'amr', coalesce(p_auth_methods, '{}'::text[]),
      'acr', nullif(trim(coalesce(p_assurance_level, '')), '')
    ) || coalesce(p_identity_context, '{}'::jsonb)
  );

  return jsonb_build_object(
    'authenticated', true,
    'identity', api.auth_identity_json(p_user, v_session, v_device, p_provider, p_groups),
    'session', jsonb_build_object(
      'id', v_session.id,
      'deviceId', v_device.id,
      'service', v_session.service,
      'provider', v_session.provider,
      'amr', v_session.auth_methods,
      'acr', coalesce(v_session.assurance_level, ''),
      'expiresAt', v_session.expires_at,
      'createdAt', v_session.created_at
    )
  );
end;
$$;

create or replace function api.auth_identity_upsert_context(
  p_provider text,
  p_external_subject text,
  p_external_issuer text,
  p_email text,
  p_email_verified boolean,
  p_name text,
  p_avatar_url text,
  p_groups text[],
  p_service text,
  p_session_token_hash text,
  p_session_expires_at timestamptz,
  p_device_key text,
  p_user_agent text,
  p_ip text,
  p_raw_claims jsonb default '{}'::jsonb,
  p_auth_methods text[] default '{}',
  p_assurance_level text default null,
  p_identity_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = auth, public, api, pg_temp
as $$
declare
  v_provider text := lower(nullif(trim(coalesce(p_provider, '')), ''));
  v_subject text := nullif(trim(coalesce(p_external_subject, '')), '');
  v_issuer text := nullif(trim(coalesce(p_external_issuer, '')), '');
  v_email text := lower(trim(coalesce(p_email, '')));
  v_user auth.users;
begin
  if v_provider is null or v_subject is null or v_issuer is null then
    raise exception 'missing identity provider, issuer, or subject';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'invalid email';
  end if;

  select u.* into v_user
  from auth.external_identities ei
  join auth.users u on u.id = ei.user_id
  where ei.provider = v_provider
    and ei.external_issuer = v_issuer
    and ei.external_subject = v_subject
  limit 1;

  if v_user.id is null then
    select * into v_user from auth.users where email_lc = v_email limit 1;
  end if;

  if v_user.id is null then
    insert into auth.users(email, email_verified_at, name, avatar_url)
    values (
      v_email,
      case when p_email_verified then now() else null end,
      nullif(trim(coalesce(p_name, '')), ''),
      nullif(trim(coalesce(p_avatar_url, '')), '')
    )
    returning * into v_user;
  else
    update auth.users
    set email = v_email,
        email_verified_at = case when p_email_verified then coalesce(email_verified_at, now()) else email_verified_at end,
        name = coalesce(nullif(trim(coalesce(p_name, '')), ''), name),
        avatar_url = coalesce(nullif(trim(coalesce(p_avatar_url, '')), ''), avatar_url),
        updated_at = now()
    where id = v_user.id
    returning * into v_user;
  end if;

  insert into auth.external_identities(
    user_id, provider, external_issuer, external_subject, email,
    email_verified, name, avatar_url, raw_claims, updated_at
  )
  values (
    v_user.id, v_provider, v_issuer, v_subject, v_email,
    coalesce(p_email_verified, false), nullif(trim(coalesce(p_name, '')), ''),
    nullif(trim(coalesce(p_avatar_url, '')), ''),
    coalesce(p_raw_claims, '{}'::jsonb), now()
  )
  on conflict(provider, external_issuer, external_subject) do update
    set user_id = excluded.user_id,
        email = excluded.email,
        email_verified = excluded.email_verified,
        name = coalesce(excluded.name, auth.external_identities.name),
        avatar_url = coalesce(excluded.avatar_url, auth.external_identities.avatar_url),
        raw_claims = auth.external_identities.raw_claims || excluded.raw_claims,
        updated_at = now();

  insert into auth.login_events(user_id, provider, service, event_type, ip, user_agent, metadata)
  values (
    v_user.id, v_provider, p_service, 'identity.upsert', p_ip, p_user_agent,
    jsonb_build_object(
      'externalIssuer', v_issuer,
      'externalSubject', v_subject,
      'amr', coalesce(p_auth_methods, '{}'::text[]),
      'acr', nullif(trim(coalesce(p_assurance_level, '')), '')
    )
  );

  return api.auth_create_session_json_context(
    v_user, v_provider, p_service, p_session_token_hash, p_session_expires_at,
    p_device_key, p_user_agent, p_ip, coalesce(p_groups, '{}'::text[]),
    coalesce(p_auth_methods, '{}'::text[]), p_assurance_level, p_identity_context
  );
end;
$$;

grant execute on function api.auth_create_session_json_context(auth.users, text, text, text, timestamptz, text, text, text, text[], text[], text, jsonb) to auth_app_rw;
grant execute on function api.auth_identity_upsert_context(text, text, text, text, boolean, text, text, text[], text, text, timestamptz, text, text, text, jsonb, text[], text, jsonb) to auth_app_rw;

commit;
