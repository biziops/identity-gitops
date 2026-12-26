begin;
set local lock_timeout='3s';
set local statement_timeout='20s';

-- Fail on a pre-existing principal rather than trusting its grants or members.
create role biziops_harbor_dispatch nologin noinherit;
grant usage on schema core to biziops_harbor_dispatch;
grant execute on function core.harbor_dispatch(uuid,text,bigint) to biziops_harbor_dispatch;
do $$
begin
 if has_table_privilege('biziops_harbor_dispatch','core.harbor_requests','SELECT,INSERT,UPDATE,DELETE')
    or has_function_privilege('authenticated','core.harbor_dispatch(uuid,text,bigint)','EXECUTE')
    or has_function_privilege('service_role','core.harbor_dispatch(uuid,text,bigint)','EXECUTE') then
   raise exception 'unexpected Harbor queue access';
 end if;
end $$;
commit;
