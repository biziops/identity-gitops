-- User-facing identity data is distinct from GoTrue login identities.
-- Organization authorization remains exclusively in core.organization_members.
begin;

create table core.user_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username citext not null unique,
  username_customized boolean not null default false,
  username_changed_at timestamptz,
  display_name text,
  avatar_source text not null default 'generated'
    check (avatar_source in ('generated', 'google', 'apple', 'upload')),
  avatar_object_key text,
  avatar_status text not null default 'pending'
    check (avatar_status in ('pending', 'ready', 'failed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint user_profiles_username_format check (
    username::text ~ '^[a-z][a-z0-9_]{2,29}$'),
  constraint user_profiles_display_name_length check (
    display_name is null or length(display_name) between 1 and 80)
);

create table core.verified_contacts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email citext not null unique,
  verified_at timestamptz not null,
  source text not null check (source in ('legacy', 'explicit')),
  created_at timestamptz not null default now()
);

create table core.pending_contact_verifications (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email citext not null,
  requested_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '1 day'
);

create table core.user_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  installation_id uuid not null,
  label text not null default '浏览器',
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  unique (user_id, installation_id),
  unique (id, user_id),
  constraint user_devices_label_length check (length(label) between 1 and 80)
);

create table core.user_session_history (
  session_id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id uuid not null,
  started_at timestamptz not null,
  last_seen_at timestamptz not null default now(),
  ended_at timestamptz,
  foreign key (device_id, user_id) references core.user_devices(id, user_id)
    on delete cascade
);
create index user_session_history_user_recent
  on core.user_session_history(user_id, started_at desc);

create table core.avatar_jobs (
  user_id uuid primary key references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'running', 'complete', 'failed')),
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default now(),
  locked_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table core.user_profiles owner to supabase_admin;
alter table core.verified_contacts owner to supabase_admin;
alter table core.pending_contact_verifications owner to supabase_admin;
alter table core.user_devices owner to supabase_admin;
alter table core.user_session_history owner to supabase_admin;
alter table core.avatar_jobs owner to supabase_admin;

create or replace function core.ensure_user_profile(p_user_id uuid)
returns void language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_name text := 'user_' || left(replace(gen_random_uuid()::text, '-', ''), 12);
begin
  insert into core.user_profiles(user_id, username)
  values (p_user_id, v_name) on conflict (user_id) do nothing;
  insert into core.avatar_jobs(user_id)
  values (p_user_id) on conflict (user_id) do nothing;
end $$;
alter function core.ensure_user_profile(uuid) owner to supabase_admin;
revoke all on function core.ensure_user_profile(uuid) from public, anon, authenticated;

create or replace function core.create_user_profile_on_signup()
returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  perform core.ensure_user_profile(new.id);
  update core.user_profiles set display_name = left(
    nullif(btrim(coalesce(new.raw_user_meta_data->>'full_name',
      new.raw_user_meta_data->>'name', '')), ''), 80)
    where user_id = new.id;
  return new;
end $$;
alter function core.create_user_profile_on_signup() owner to supabase_admin;
create trigger identity_user_profile after insert on auth.users
  for each row execute function core.create_user_profile_on_signup();

select core.ensure_user_profile(id) from auth.users;
update core.user_profiles p set display_name = left(
  nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name',
    u.raw_user_meta_data->>'name', '')), ''), 80)
from auth.users u where u.id = p.user_id and p.display_name is null
  and nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name',
    u.raw_user_meta_data->>'name', '')), '') is not null;
-- The existing cohort is explicitly grandfathered. Future OAuth emails are not.
insert into core.verified_contacts(user_id, email, verified_at, source)
select id, email, coalesce(email_confirmed_at, now()), 'legacy'
from auth.users where nullif(email, '') is not null;

create or replace function core.confirm_pending_contact()
returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  if new.email_confirmed_at is not null and new.email is not null
     and exists(select 1 from core.pending_contact_verifications p
       where p.user_id = new.id and p.email = new.email
         and p.expires_at > now()) then
    insert into core.verified_contacts(user_id, email, verified_at, source)
    values (new.id, new.email, new.email_confirmed_at, 'explicit')
    on conflict (user_id) do update set email = excluded.email,
      verified_at = excluded.verified_at, source = 'explicit';
    delete from core.pending_contact_verifications where user_id = new.id;
  end if;
  return new;
end $$;
alter function core.confirm_pending_contact() owner to supabase_admin;
create trigger identity_confirm_contact after update of email, email_confirmed_at
  on auth.users for each row execute function core.confirm_pending_contact();

create or replace function core.protect_admin_personal_parent()
returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  if old.kind = 'personal' and new.parent_ref is distinct from old.parent_ref
    and exists(select 1 from core.organization_members m
      where m.tenant_ref = 'admin' and m.user_id = old.personal_owner_id
        and m.status = 'active') then
    raise exception 'root organization members cannot be moved'
      using errcode = '42501';
  end if;
  return new;
end $$;
alter function core.protect_admin_personal_parent() owner to supabase_admin;
create trigger identity_protect_admin_personal_parent before update of parent_ref
  on core.organizations for each row execute function core.protect_admin_personal_parent();

create or replace function api.my_profile()
returns jsonb language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object(
    'username', p.username, 'displayName', p.display_name,
    'contactEmail', c.email, 'contactVerifiedAt', c.verified_at,
    'avatarSource', p.avatar_source, 'avatarObjectKey', p.avatar_object_key,
    'avatarStatus', p.avatar_status,
    'usernameChangedAt', p.username_changed_at)
  from core.user_profiles p left join core.verified_contacts c using (user_id)
  where p.user_id = api.current_user_id()
$$;
alter function api.my_profile() owner to supabase_admin;
revoke all on function api.my_profile() from public, anon;
grant execute on function api.my_profile() to authenticated;

create or replace function api.update_my_profile(
  p_username text default null, p_display_name text default null)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id(); v_old core.user_profiles;
        v_username text := lower(btrim(p_username));
begin
  if v_user is null then raise exception 'authentication required' using errcode = '28000'; end if;
  select * into v_old from core.user_profiles where user_id = v_user for update;
  if p_username is not null then
    if v_username !~ '^[a-z][a-z0-9_]{2,29}$'
       or v_username in ('admin','root','support','re8ch','personal','login','auth') then
      raise exception 'invalid username';
    end if;
    if v_username <> v_old.username::text and v_old.username_customized
       and v_old.username_changed_at > now() - interval '30 days' then
      raise exception 'username can only change once every 30 days';
    end if;
  end if;
  if p_display_name is not null and
      (nullif(btrim(p_display_name), '') is null or length(btrim(p_display_name)) > 80) then
    raise exception 'invalid display name';
  end if;
  update core.user_profiles set
    username = coalesce(v_username, username),
    username_customized = username_customized or (v_username is not null and v_username <> v_old.username::text),
    username_changed_at = case when v_username is not null and v_username <> v_old.username::text
      then now() else username_changed_at end,
    display_name = coalesce(btrim(p_display_name), display_name), updated_at = now()
    where user_id = v_user;
  return api.my_profile();
end $$;
alter function api.update_my_profile(text, text) owner to supabase_admin;
revoke all on function api.update_my_profile(text, text) from public, anon;
grant execute on function api.update_my_profile(text, text) to authenticated;

create or replace function api.begin_contact_verification(p_email text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid := api.current_user_id(); v_email text := lower(btrim(p_email));
begin
  if v_user is null then raise exception 'authentication required' using errcode = '28000'; end if;
  if v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
     or length(v_email) > 254 then raise exception 'invalid email'; end if;
  if exists(select 1 from core.verified_contacts where email = v_email and user_id <> v_user) then
    raise exception 'email already bound';
  end if;
  insert into core.pending_contact_verifications(user_id, email)
  values (v_user, v_email) on conflict (user_id) do update
    set email = excluded.email, requested_at = now(), expires_at = now() + interval '1 day';
  return jsonb_build_object('pendingEmail', v_email);
end $$;
alter function api.begin_contact_verification(text) owner to supabase_admin;
revoke all on function api.begin_contact_verification(text) from public, anon;
grant execute on function api.begin_contact_verification(text) to authenticated;

revoke all on core.user_profiles, core.verified_contacts,
  core.pending_contact_verifications, core.user_devices,
  core.user_session_history, core.avatar_jobs from public, anon, authenticated;
commit;
