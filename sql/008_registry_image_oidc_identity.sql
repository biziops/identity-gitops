alter table image.users
  alter column password_hash drop not null,
  add column if not exists external_subject text,
  add column if not exists external_issuer text,
  add column if not exists identity_provider text,
  add column if not exists identity_groups text[] not null default '{}',
  add column if not exists last_login_at timestamptz;

create unique index if not exists users_external_identity_uidx
  on image.users(external_issuer, external_subject)
  where external_issuer is not null and external_subject is not null;

create or replace function api.image_user_json(p_user image.users)
returns jsonb
language sql
stable
security definer
set search_path = image, public, pg_temp
as $$
  select jsonb_build_object(
    'id', p_user.id,
    'email', p_user.email,
    'name', p_user.name,
    'role', p_user.role,
    'status', p_user.status,
    'emailVerified', p_user.email_verified_at is not null,
    'externalSubject', p_user.external_subject,
    'externalIssuer', p_user.external_issuer,
    'identityProvider', p_user.identity_provider,
    'identityGroups', p_user.identity_groups,
    'lastLoginAt', p_user.last_login_at,
    'createdAt', p_user.created_at
  );
$$;

create or replace function api.image_identity_upsert(
  p_external_subject text,
  p_external_issuer text,
  p_identity_provider text,
  p_email text,
  p_name text default null,
  p_groups text[] default '{}',
  p_email_verified boolean default true
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = image, public, api, pg_temp
as $$
declare
  v_subject text := nullif(trim(coalesce(p_external_subject, '')), '');
  v_issuer text := nullif(trim(coalesce(p_external_issuer, '')), '');
  v_email text := lower(trim(coalesce(p_email, '')));
  v_groups text[] := coalesce(p_groups, '{}'::text[]);
  v_user image.users;
  v_role text := 'user';
begin
  if v_subject is null or v_issuer is null then
    raise exception 'missing identity subject';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'invalid identity email';
  end if;
  if v_groups && array['re8ch-admins','service:image:admin']::text[] then
    v_role := 'admin';
  end if;

  select * into v_user
  from image.users
  where external_issuer = v_issuer and external_subject = v_subject
  limit 1;

  if v_user.id is null then
    select * into v_user
    from image.users
    where email_lc = v_email
    limit 1;
  end if;

  if v_user.id is null then
    insert into image.users(
      email, name, password_hash, status, email_verified_at,
      external_subject, external_issuer, identity_provider, identity_groups,
      role, last_login_at
    )
    values (
      v_email, nullif(trim(coalesce(p_name, '')), ''), null, 'active',
      case when p_email_verified then now() else null end,
      v_subject, v_issuer, nullif(trim(coalesce(p_identity_provider, '')), ''),
      v_groups, v_role, now()
    )
    returning * into v_user;

    insert into image.audit_events(actor_user_id, action, target_type, target_id, metadata)
    values (v_user.id, 'user.identity_create', 'user', v_user.id::text,
      jsonb_build_object('issuer', v_issuer, 'subject', v_subject, 'provider', p_identity_provider));
  else
    update image.users
    set email = v_email,
        name = coalesce(nullif(trim(coalesce(p_name, '')), ''), name),
        status = case when status = 'pending_verification' then 'active' else status end,
        email_verified_at = case when p_email_verified then coalesce(email_verified_at, now()) else email_verified_at end,
        external_subject = v_subject,
        external_issuer = v_issuer,
        identity_provider = nullif(trim(coalesce(p_identity_provider, '')), ''),
        identity_groups = v_groups,
        role = case when v_role = 'admin' then 'admin' else role end,
        last_login_at = now(),
        updated_at = now()
    where id = v_user.id
    returning * into v_user;

    insert into image.audit_events(actor_user_id, action, target_type, target_id, metadata)
    values (v_user.id, 'user.identity_update', 'user', v_user.id::text,
      jsonb_build_object('issuer', v_issuer, 'subject', v_subject, 'provider', p_identity_provider));
  end if;

  return api.image_user_json(v_user);
end;
$$;

grant execute on function api.image_identity_upsert(text, text, text, text, text, text[], boolean) to image_app_rw;
