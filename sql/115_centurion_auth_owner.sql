begin;
-- GoTrue owns session RLS. This one-shot operation takes no caller-controlled
-- identifiers. Its writes commit only with the Identity owner transaction.
create table auth.centurion_retirement_115 (
 singleton boolean primary key check(singleton),
 retired_at timestamptz not null default clock_timestamp(),
 session_count bigint not null,refresh_count bigint not null
);
revoke all on auth.centurion_retirement_115 from public,anon,authenticated,service_role,supabase_admin;
create function auth.retire_centurion_sessions_115() returns void language plpgsql
security definer set search_path=pg_catalog,pg_temp as $$
declare targets uuid[]; n bigint; r bigint;
begin
 select array_agg(u.id) into targets from auth.users u
 join (values
  ('a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd'::uuid,'aurora@re8ch.com'),
  ('789281c2-4061-4e77-b9fd-39d7cec19a86'::uuid,'eclipse@re8ch.com'),
  ('01c1f48a-4dbb-41c3-b40f-91eaf95601d3'::uuid,'magnetar@re8ch.com'),
  ('684ba73e-9b76-4304-a596-b1b79369503c'::uuid,'nebula@re8ch.com'),
  ('c0205824-f743-4fb2-829e-fc5787c37332'::uuid,'pulsar@re8ch.com'),
  ('45904ee8-df18-48f2-b5aa-0366a8631a47'::uuid,'quasar@re8ch.com'),
  ('c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82'::uuid,'redshift@re8ch.com'),
  ('8336188a-26d4-4f98-98e8-04a4afda6bd3'::uuid,'solaris@re8ch.com'),
  ('89231e9b-a323-4034-80a3-c04e068269f7'::uuid,'supernova@re8ch.com'),
  ('719d72b1-ce78-467a-9cdf-76c852ebf379'::uuid,'zenith@re8ch.com')
 ) expected(id,email) on u.id=expected.id and u.email=expected.email
 where u.deleted_at is null and u.email_confirmed_at is not null;
 if cardinality(targets) is distinct from 10 then raise exception 'Centurion account mismatch'; end if;
 insert into auth.centurion_retirement_115(singleton,session_count,refresh_count) values(true,0,0);
 update auth.sessions set not_after=clock_timestamp()
 where user_id=any(targets) and (not_after is null or not_after>clock_timestamp());
 get diagnostics n=row_count;
 update auth.refresh_tokens t set revoked=true
 where not t.revoked and exists(select from auth.sessions s where s.id=t.session_id and s.user_id=any(targets));
 get diagnostics r=row_count;
 update auth.centurion_retirement_115 set session_count=n,refresh_count=r;
 revoke execute on function auth.retire_centurion_sessions_115() from supabase_admin;
 raise notice 'Centurion expired sessions %, revoked refresh records %',n,r;
end $$;
revoke all on function auth.retire_centurion_sessions_115() from public,anon,authenticated,service_role;
grant execute on function auth.retire_centurion_sessions_115() to supabase_admin;
commit;
