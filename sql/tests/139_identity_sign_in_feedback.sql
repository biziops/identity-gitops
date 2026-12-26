-- Isolated empty PostgreSQL database only.
\ir 114_identity_agent_enrollment.sql
-- The fixture above has no administrator check; this is the rule of 026.
create function core.is_platform_admin(p_user uuid) returns boolean language sql stable as $$
 select exists(select from core.organization_members m where m.user_id=p_user and m.tenant_ref='admin'
  and m.status='active' and m.role in ('owner','admin'))
$$;
\ir ../139_identity_sign_in_feedback.sql

create function pg_temp.refused(statement text,state text) returns void language plpgsql as $$
begin
 begin
  execute statement;
 exception when others then
  if sqlstate=state then return; end if;
  raise;
 end;
 raise exception 'accepted: %',statement;
end $$;

do $$
declare boss uuid:=gen_random_uuid(); member uuid:=gen_random_uuid(); one uuid:=gen_random_uuid(); r jsonb;
begin
 if not has_function_privilege('anon','api.report_sign_in_problem(uuid,text,text,text,integer,text,text)','execute')
 or has_function_privilege('anon','api.admin_sign_in_problems(integer)','execute')
 or has_table_privilege('anon','core.sign_in_problems','select')
 or has_table_privilege('authenticated','core.sign_in_problems','select') then raise exception 'wrong privilege'; end if;

 if not api.report_sign_in_problem(one,'consent','oauth_authorization_not_found',null,404,'STSIL.com')
 or not api.report_sign_in_problem(one,'consent','oauth_authorization_not_found',null,404,'stsil.com','  It said unavailable ')
 or not api.report_sign_in_problem(one,'consent','oauth_authorization_not_found',null,404,'stsil.com','replaced') then
  raise exception 'report refused'; end if;
 if (select count(*) from core.sign_in_problems)<>1
 or (select note||site from core.sign_in_problems)<>'It said unavailablestsil.com' then raise exception 'note'; end if;
 perform pg_temp.refused(format('select api.report_sign_in_problem(%L,''elsewhere'',''x'')',gen_random_uuid()),'23514');
 perform pg_temp.refused(format('select api.report_sign_in_problem(%L,''code'',''a@b.example'')',gen_random_uuid()),'23514');
 perform pg_temp.refused(format('select api.report_sign_in_problem(%L,''code'',''x'',p_note=>%L)',gen_random_uuid(),repeat('n',1001)),'23514');

 insert into auth.users(id) values(boss),(member);
 insert into core.organizations values('admin','system','active') on conflict do nothing;
 insert into core.organization_members(user_id,tenant_ref,role) values(boss,'admin','owner'),(member,'re8ch','member');
 perform set_config('fixture.session','active',true);
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',member)::text,true);
 perform pg_temp.refused('select api.admin_sign_in_problems()','42501');
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',boss)::text,true);
 r:=api.admin_sign_in_problems();
 if r->'groups'->0->>'reports'<>'1' or r->'notes'->0->>'note'<>'It said unavailable' then raise exception 'summary %',r; end if;

 insert into core.sign_in_problems(report_id,stage,code) select gen_random_uuid(),'start','flood' from generate_series(1,999);
 if api.report_sign_in_problem(gen_random_uuid(),'start','one_more') then raise exception 'no hourly limit'; end if;
 if not api.report_sign_in_problem(one,'consent','x') then raise exception 'a known report must stay open'; end if;
 update core.sign_in_problems set reported_at=clock_timestamp()-interval '91 days' where code='flood';
 perform api.report_sign_in_problem(gen_random_uuid(),'start','one_more');
 if (select count(*) from core.sign_in_problems)<>2 then
  raise exception 'retention'; end if;
end $$;
