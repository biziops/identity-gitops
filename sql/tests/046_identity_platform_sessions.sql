begin;
do $$ begin
 if not (select relrowsecurity from pg_class where oid='auth.sessions'::regclass)
    or not (select relrowsecurity from pg_class where oid='auth.refresh_tokens'::regclass) then
   raise exception 'fixture must reproduce production GoTrue RLS';
 end if;
 if has_function_privilege('authenticated','auth.platform_session_active()','execute')
    or has_function_privilege('anon','auth.platform_session_active()','execute') then
   raise exception 'private session helper exposed to browser roles';
 end if;
end $$;
insert into auth.sessions(id,user_id) values
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','11111111-1111-1111-1111-111111111111'),
 ('cccccccc-cccc-cccc-cccc-cccccccccccc','11111111-1111-1111-1111-111111111111'),
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','22222222-2222-2222-2222-222222222222');
insert into auth.refresh_tokens(session_id,revoked) values
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',false),
 ('cccccccc-cccc-cccc-cccc-cccccccccccc',false),
 ('dddddddd-dddd-dddd-dddd-dddddddddddd',false);
-- Reproduce the regression: column privileges cannot make rows visible through RLS.
grant select(id) on auth.sessions to supabase_admin;
set local role supabase_admin;
do $$ begin
 if exists(select 1 from auth.sessions) then raise exception 'test role unexpectedly bypasses GoTrue RLS';end if;
end $$;
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","session_id":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb","aal":"aal1"}',true);
do $$ begin
 if api.platform_session_entitlement()->>'platformAdmin' <> 'true' then raise exception 'AAL1 admin session denied';end if;
end $$;
reset role;
update core.organization_members set status='suspended' where tenant_ref='admin' and user_id='11111111-1111-1111-1111-111111111111';
set local role authenticated;
do $$ begin
 if api.platform_session_entitlement()->>'platformAdmin' <> 'true' then raise exception 'same login session was reevaluated';end if;
end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","session_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","aal":"aal1"}',true);
do $$ begin
 if api.platform_session_entitlement()->>'platformAdmin' <> 'false' then raise exception 'new login reused old grant';end if;
end $$;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","session_id":"dddddddd-dddd-dddd-dddd-dddddddddddd","aal":"aal2"}',true);
do $$ begin
 if api.platform_session_entitlement()->>'platformAdmin' <> 'false' then raise exception 'ordinary user gained platform tools';end if;
end $$;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","session_id":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb","aal":"aal2"}',true);
do $$ begin
 begin perform api.platform_session_entitlement();raise exception 'cross-user session accepted';exception when sqlstate '28000' then null;end;
end $$;
reset role;
update auth.refresh_tokens set revoked=true where session_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","session_id":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb","aal":"aal1"}',true);
do $$ begin
 begin perform api.platform_session_entitlement();raise exception 'revoked session accepted';exception when sqlstate '28000' then null;end;
end $$;
reset role;
update auth.sessions set not_after=now()-interval '1 second' where id='cccccccc-cccc-cccc-cccc-cccccccccccc';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","session_id":"cccccccc-cccc-cccc-cccc-cccccccccccc"}',true);
do $$ begin
 begin perform api.platform_session_entitlement();raise exception 'expired session accepted';exception when sqlstate '28000' then null;end;
end $$;
reset role;
-- HMAC refresh sessions do not require a legacy refresh_tokens row.
insert into auth.sessions(id,user_id,refresh_token_counter,refresh_token_hmac_key)
values ('ffffffff-ffff-ffff-ffff-ffffffffffff','11111111-1111-1111-1111-111111111111',1,'test-only-hmac');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-1111-1111-111111111111","session_id":"ffffffff-ffff-ffff-ffff-ffffffffffff"}',true);
select api.platform_session_entitlement();
reset role;
delete from auth.sessions where id='ffffffff-ffff-ffff-ffff-ffffffffffff';
set local role authenticated;
do $$ begin
 begin perform api.platform_session_entitlement();raise exception 'logged-out HMAC session accepted';exception when sqlstate '28000' then null;end;
end $$;
rollback;
