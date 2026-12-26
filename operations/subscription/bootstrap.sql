-- One-time customer installation. Release and rollback never replace the data.
begin;
create role biziops_preferences_owner nologin noinherit;
create schema biziops_prefs;
revoke all on schema biziops_prefs from public;
create table biziops_prefs.entries (
  id uuid primary key default gen_random_uuid(),
  subject uuid not null references auth.users(id) on delete cascade,
  kind text not null check(kind in ('theme','locale')),
  value text not null check(length(value) between 1 and 32),
  unique(subject,kind)
);
alter table biziops_prefs.entries enable row level security;
alter table biziops_prefs.entries force row level security;
grant usage on schema api, biziops_prefs to biziops_preferences_owner;
grant execute on function api.current_user_id() to biziops_preferences_owner;
grant select,insert,delete,update(value) on biziops_prefs.entries to biziops_preferences_owner;
create policy only_subject on biziops_prefs.entries to biziops_preferences_owner
  using (subject = api.current_user_id()) with check (subject = api.current_user_id());
create function biziops_prefs.active_subject() returns boolean language sql stable
  security definer set search_path=pg_catalog,pg_temp as $$
  select exists(select from auth.users where id=api.current_user_id() and deleted_at is null)
$$;
alter function biziops_prefs.active_subject() owner to supabase_admin;
revoke all on function biziops_prefs.active_subject() from public;
grant execute on function biziops_prefs.active_subject() to biziops_preferences_owner;
commit;
