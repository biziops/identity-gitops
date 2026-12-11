begin;
insert into auth.sessions(id,user_id) values('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','11111111-1111-1111-1111-111111111111');
insert into auth.refresh_tokens(session_id,revoked) values('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee',false);
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-1111-1111-111111111111","session_id":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","aal":"aal1"}',true);
select api.platform_session_entitlement();
select api.create_child_organization('admin','session-org','Session Organization');
select api.rename_organization('session-org','Renamed');
select api.set_organization_member('session-org','11111111-1111-1111-1111-111111111111','owner');
select api.set_organization_member('session-org','22222222-2222-2222-2222-222222222222','member');
do $$ begin
 if api.platform_organization_get('session-org')->>'displayName'<>'Renamed' then raise exception 'organization read mismatch';end if;
 if jsonb_array_length(api.platform_organization_members('session-org')->'members')<>2 then raise exception 'member list mismatch';end if;
 begin perform api.remove_organization_member('session-org','11111111-1111-1111-1111-111111111111');raise exception 'last owner removed';exception when raise_exception then if sqlerrm='last owner removed' then raise;end if;end;
 begin perform api.archive_organization('admin');raise exception 'Admin root archived';exception when raise_exception then if sqlerrm='Admin root archived' then raise;end if;end;
end $$;
select api.remove_organization_member('session-org','22222222-2222-2222-2222-222222222222');
select api.archive_organization('session-org');
select set_config('request.jwt.claims','{"sub":"22222222-2222-2222-2222-222222222222","session_id":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","aal":"aal2"}',true);
do $$ begin
 begin perform api.platform_organization_get('admin');raise exception 'cross-user session grant accepted';exception when insufficient_privilege then null;end;
end $$;
rollback;
