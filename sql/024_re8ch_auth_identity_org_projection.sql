begin;

-- auth.organization_members is owned by the database bootstrap role. Keep the
-- externally callable identity renderer on the narrower auth_admin role and
-- obtain membership through the postgres-owned SECURITY DEFINER helper.
-- This also prevents a later table-grant drift from breaking OAuth callbacks.
create or replace function api.auth_identity_json(
  p_user auth.users,
  p_session auth.sessions default null,
  p_device auth.devices default null,
  p_provider text default null,
  p_groups text[] default '{}'
)
returns jsonb language sql stable security definer
set search_path=auth,public,api,pg_temp as $$
  with effective as (
    select api.auth_effective_groups(p_user.id, p_groups) as groups
  )
  select jsonb_build_object(
    'subject', 're8ch:user:' || p_user.id::text,
    'issuer', 'https://api.re8ch.com/auth',
    'email', p_user.email,
    'emailVerified', p_user.email_verified_at is not null,
    'phone', coalesce((
      select regexp_replace(ei.external_subject, '^phone:', '')
      from auth.external_identities ei
      where ei.user_id=p_user.id
        and ei.provider=coalesce(p_provider,p_session.provider,'')
        and ei.external_subject like 'phone:%'
      order by ei.updated_at desc limit 1
    ), ''),
    'name', coalesce(p_user.name, ''),
    'avatarUrl', coalesce(p_user.avatar_url, ''),
    'provider', coalesce(p_provider, p_session.provider, ''),
    'groups', effective.groups,
    'organizations', coalesce((
      select jsonb_agg(jsonb_build_object(
        'tenantRef', split_part(value, ':', 2),
        'displayName', split_part(value, ':', 2),
        'role', split_part(value, ':', 3)
      ) order by value)
      from unnest(effective.groups) value
      where value ~ '^tenant:[^:]+:[^:]+$'
    ), '[]'::jsonb),
    'sessionId', case when p_session.id is null then '' else p_session.id::text end,
    'deviceId', case when p_device.id is null then '' else p_device.id::text end,
    'fleetDeviceId', coalesce(p_device.fleet_device_id, ''),
    'deviceTrust', coalesce(p_device.device_trust, ''),
    'amr', coalesce(p_session.auth_methods, '{}'::text[]),
    'acr', coalesce(p_session.assurance_level, ''),
    'expiresAt', p_session.expires_at
  ) from effective;
$$;

grant execute on function api.auth_identity_json(auth.users,auth.sessions,auth.devices,text,text[]) to auth_app_ro,auth_app_rw;

commit;
