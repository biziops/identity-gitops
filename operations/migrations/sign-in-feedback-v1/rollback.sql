begin;
-- Deletes every collected report.
drop function api.admin_sign_in_problems(integer);
drop function api.report_sign_in_problem(uuid,text,text,text,integer,text,text);
drop table core.sign_in_problems;
notify pgrst, 'reload schema';
commit;
