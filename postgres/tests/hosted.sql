alter role installer bypassrls;
set role installer;
\ir ../hosted/identity.sql
reset role;

set role authenticated;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
do $$begin
 assert api.ensure_personal_organization()='personal-00000000-0000-4000-8000-000000000001';
 perform api.ensure_personal_organization();
 assert (select count(*)=1 and bool_and(role='owner') from api.my_organizations());
 assert not has_function_privilege('anon','api.ensure_personal_organization()','execute');
end$$;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000001"}';
do $$begin
 assert api.current_user_id() is null;
 begin
  perform api.ensure_personal_organization();
  raise exception 'accepted mismatched session';
 exception when insufficient_privilege then null;
 end;
end$$;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002"}';
do $$begin
 assert not exists(select from api.my_organizations());
 perform api.ensure_personal_organization();
 assert (select count(*)=1 from core.organizations);
end$$;
reset role;
update core.organization_members set status='suspended';
set role authenticated;
do $$begin
 begin
  perform api.ensure_personal_organization();
  raise exception 'restored suspended membership';
 exception when insufficient_privilege then null;
 end;
end$$;
reset role;
update auth.sessions set not_after=now();
set role authenticated;
do $$begin assert api.current_user_id() is null; end$$;
reset role;
alter role installer nobypassrls;
