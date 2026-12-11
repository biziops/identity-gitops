begin;
insert into auth.sessions(id,user_id) values('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','11111111-1111-1111-1111-111111111111');
insert into auth.refresh_tokens(session_id,revoked) values('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee',false);
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-1111-1111-111111111111","session_id":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","aal":"aal1"}',true);
select api.platform_session_entitlement();
do $$ declare u uuid := '33333333-3333-3333-3333-333333333333';begin
 if jsonb_array_length(api.platform_users()->'users')<3 then raise exception 'user list incomplete';end if;
 if api.platform_user_update(u,'Changed')->>'displayName'<>'Changed' then raise exception 'update lost';end if;
 if api.platform_users(u)->>'displayName'<>'Changed' then raise exception 'read does not use canonical profile';end if;
 if jsonb_array_length(api.platform_user_delete_guard(u)->'personalOrganizations')<>1 then raise exception 'personal dependencies not returned';end if;
 begin perform api.platform_user_delete_guard('11111111-1111-1111-1111-111111111111');raise exception 'self delete allowed';exception when unique_violation then null;end;
 begin perform api.platform_user_delete_guard('22222222-2222-2222-2222-222222222222');raise exception 'member delete allowed';exception when unique_violation then null;end;
 begin perform api.platform_users('99999999-9999-9999-9999-999999999999');raise exception 'missing user accepted';exception when no_data_found then null;end;
 begin perform api.platform_users(null,0,101);raise exception 'unbounded pagination';exception when invalid_parameter_value then null;end;
 begin perform api.platform_user_update(u,' ');raise exception 'empty name allowed';exception when invalid_parameter_value then null;end;
end $$;
reset role;
update auth.users set deleted_at=now() where id='33333333-3333-3333-3333-333333333333';
set local role authenticated;
do $$ begin
 begin perform api.platform_users('33333333-3333-3333-3333-333333333333');raise exception 'deleted user readable';exception when no_data_found then null;end;
 begin perform api.platform_user_update('33333333-3333-3333-3333-333333333333','Revive');raise exception 'deleted user updated';exception when no_data_found then null;end;
end $$;
select set_config('request.jwt.claims','{"sub":"22222222-2222-2222-2222-222222222222","session_id":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"}',true);
do $$ begin
 begin perform api.platform_users();raise exception 'cross-user grant accepted';exception when insufficient_privilege then null;end;
 begin perform api.platform_user_update('33333333-3333-3333-3333-333333333333','Forbidden');raise exception 'cross-user write accepted';exception when insufficient_privilege then null;end;
 begin perform api.platform_user_delete_guard('33333333-3333-3333-3333-333333333333');raise exception 'cross-user delete accepted';exception when insufficient_privilege then null;end;
end $$;
rollback;
