-- Fail installation if the project owner cannot verify live Auth sessions.
set local row_security = off;
select s.id,s.user_id,s.not_after,u.id,u.deleted_at,u.banned_until,u.is_anonymous
from auth.sessions s join auth.users u on u.id=s.user_id limit 0;

create function api.current_user_id() returns uuid language sql stable security definer
set search_path=pg_catalog,pg_temp set row_security=off as $$
 select s.user_id from auth.sessions s join auth.users u on u.id=s.user_id
 cross join (select nullif(current_setting('request.jwt.claims',true),'')::jsonb j) claims
 where s.id=(j->>'session_id')::uuid and s.user_id=(j->>'sub')::uuid
 and (s.not_after is null or s.not_after>statement_timestamp())
 and u.deleted_at is null and not u.is_anonymous
 and (u.banned_until is null or u.banned_until<=statement_timestamp())
$$;
