-- Run as the owner of auth.sessions, in the identity database.
-- Pass the installing role as a psql variable. No access to raw sessions is granted.
begin;
create schema biziops_session;
revoke all on schema biziops_session from public;
create function biziops_session.current_user_id() returns uuid language sql stable security definer
set search_path=pg_catalog,pg_temp as $$
 select s.user_id from auth.sessions s
 cross join (select nullif(current_setting('request.jwt.claims',true),'')::jsonb j) claims
 where s.id=(j->>'session_id')::uuid and s.user_id=(j->>'sub')::uuid
 and (s.not_after is null or s.not_after>now())
$$;
revoke all on function biziops_session.current_user_id() from public;
grant usage on schema biziops_session to :"installer";
grant execute on function biziops_session.current_user_id() to :"installer";
grant usage on schema auth to :"installer";
grant references(id) on auth.users to :"installer";
commit;
