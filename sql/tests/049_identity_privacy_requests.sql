begin;
do $$ begin
 if has_function_privilege('anon','api.my_identity_export()','execute') or
    has_function_privilege('authenticated','core.require_privacy_session()','execute') or
    has_table_privilege('authenticated','core.account_request_events','select') or
    has_table_privilege('authenticated','core.account_request_events','update') then
  raise exception 'private helper or audit access exposed';
 end if;
end $$;
insert into auth.sessions(id,user_id) values
 ('dddddddd-dddd-dddd-dddd-dddddddddd01','11111111-1111-1111-1111-111111111111'),
 ('dddddddd-dddd-dddd-dddd-dddddddddd02','22222222-2222-2222-2222-222222222222');
insert into auth.refresh_tokens(session_id,revoked) values
 ('dddddddd-dddd-dddd-dddd-dddddddddd01',false),('dddddddd-dddd-dddd-dddd-dddddddddd02',false);
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"22222222-2222-2222-2222-222222222222","session_id":"dddddddd-dddd-dddd-dddd-dddddddddd02","aal":"aal1"}',true);
do $$ declare r jsonb; other jsonb;begin
 r:=api.request_account_action('delete');
 if api.request_account_action('delete')->>'id'<>r->>'id' then raise exception 'duplicate request';end if;
 if jsonb_array_length(api.request_account_action('delete')->'history')<>1 then raise exception 'duplicate event';end if;
 begin perform api.request_account_action(null);raise exception 'null accepted';exception when invalid_parameter_value then null;end;
 begin perform api.admin_account_requests();raise exception 'ordinary user got admin queue';exception when insufficient_privilege then null;end;
 begin perform api.admin_update_account_request((r->>'id')::uuid,1,'in_progress','bad');raise exception 'ordinary user wrote admin status';exception when insufficient_privilege then null;end;
 begin perform api.cancel_account_request((r->>'id')::uuid,0);raise exception 'stale version accepted';exception when unique_violation then null;end;
 other:=api.cancel_account_request((r->>'id')::uuid,1);
 if other->>'status'<>'cancelled' then raise exception 'cancel failed';end if;
 if api.request_account_action('delete')->>'id'=r->>'id' then raise exception 'cannot request again after cancel';end if;
 if api.my_identity_export()->>'userId'<>'22222222-2222-2222-2222-222222222222' then raise exception 'export owner wrong';end if;
 if api.my_identity_export()::text ~ 'harry@|refresh_token|encrypted_password|session_id|evidenceRef' then raise exception 'private export leak';end if;
end $$;
select set_config('request.jwt.claims','{"sub":"11111111-1111-1111-1111-111111111111","session_id":"dddddddd-dddd-dddd-dddd-dddddddddd01","aal":"aal1"}',true);
do $$ begin
 begin perform api.admin_account_requests();raise exception 'aal1 without grant accepted';exception when insufficient_privilege then null;end;
end $$;
select api.platform_session_entitlement();
do $$ declare r jsonb;begin
 select x into r from jsonb_array_elements(api.admin_account_requests()) x where x->>'userId'='22222222-2222-2222-2222-222222222222';
 begin perform api.cancel_account_request((r->>'id')::uuid,1);raise exception 'cross-user cancellation allowed';exception when sqlstate 'PT404' then null;end;
 begin perform api.admin_update_account_request((r->>'id')::uuid,1,'completed','done','case/1');raise exception 'pending completion allowed';exception when unique_violation then null;end;
 r:=api.admin_update_account_request((r->>'id')::uuid,1,'in_progress','Contacting service owners');
 begin perform api.admin_update_account_request((r->>'id')::uuid,2,'completed','done');raise exception 'missing evidence allowed';exception when invalid_parameter_value then null;end;
 r:=api.admin_update_account_request((r->>'id')::uuid,2,'completed','Fulfilled after service owner review','case/1');
 if jsonb_array_length(r->'history')<>3 or r->>'status'<>'completed' then raise exception 'completion history missing';end if;
 begin perform api.admin_update_account_request((r->>'id')::uuid,3,'in_progress','reopen');raise exception 'terminal state reopened';exception when unique_violation then null;end;
end $$;
reset role;
delete from auth.sessions where id='dddddddd-dddd-dddd-dddd-dddddddddd02';
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"22222222-2222-2222-2222-222222222222","session_id":"dddddddd-dddd-dddd-dddd-dddddddddd02","aal":"aal1"}',true);
do $$ begin
 begin perform api.my_identity_export();raise exception 'revoked session exported';exception when invalid_authorization_specification then null;end;
 begin perform api.my_account_requests();raise exception 'revoked session read';exception when invalid_authorization_specification then null;end;
 begin perform api.request_account_action('export');raise exception 'revoked session wrote';exception when invalid_authorization_specification then null;end;
end $$;
rollback;
