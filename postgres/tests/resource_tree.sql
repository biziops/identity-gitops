-- Who may read which organization through api.bifurcate_resource_tree(), on the split fixture.
\set ON_ERROR_STOP 1
begin;
delete from core.organization_members;
delete from core.organizations;
insert into core.organizations(tenant_ref,status,display_name,kind,parent_ref) values
 ('admin','active','Root','system',null),
 ('top','active','Top','enterprise','admin'),
 ('mid','active','Mid','enterprise','top'),
 ('low','active','Low','enterprise','mid'),
 ('gone','suspended','Gone','enterprise','top'),
 ('under-gone','active','Under gone','enterprise','gone'),
 ('other','active','Other','enterprise','admin'),
 ('personal-1','active','Personal','personal','top'),
 ('personal-2','active','Personal','personal','mid');
create function pg_temp.reads(role_name text,org text,aal text) returns text language plpgsql as $$
declare uid uuid:='00000000-0000-4000-8000-000000000001'; r jsonb;
begin
 delete from core.organization_members;
 insert into core.organization_members(user_id,tenant_ref,status,role) values
  (uid,'personal-1','active','owner'),(uid,org,'active',role_name);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',uid,'aal',aal,
  'session_id','10000000-0000-4000-8000-000000000001')::text,true);
 set local role authenticated;
 r:=api.bifurcate_resource_tree();
 reset role;
 if jsonb_typeof(r->'items')<>'array' or jsonb_typeof(r->'allocations')<>'array' then raise exception 'shape %',r; end if;
 return (select string_agg(x,',' order by x) from jsonb_array_elements_text(r->'organizations') x);
end$$;
create function pg_temp.expect(actual text,wanted text) returns void language plpgsql as $$
begin if actual is distinct from wanted then raise exception 'read %, expected %',actual,wanted; end if; end$$;
do $$begin
 perform pg_temp.expect(pg_temp.reads('owner','top','aal1'),'low,mid,personal-1,top');
 perform pg_temp.expect(pg_temp.reads('admin','mid','aal1'),'low,mid,personal-1');
 -- Never upwards or sideways, and not through a member or billing role.
 perform pg_temp.expect(pg_temp.reads('owner','low','aal2'),'low,personal-1');
 perform pg_temp.expect(pg_temp.reads('member','top','aal2'),'personal-1,top');
 perform pg_temp.expect(pg_temp.reads('billing','top','aal2'),'personal-1,top');
 -- The platform root needs the administrator step-up.
 perform pg_temp.expect(pg_temp.reads('owner','admin','aal1'),'admin,personal-1');
 perform pg_temp.expect(pg_temp.reads('owner','admin','aal2'),'admin,low,mid,other,personal-1,top');
 if has_function_privilege('anon','api.bifurcate_resource_tree()','execute')
  or has_function_privilege('service_role','api.bifurcate_resource_tree()','execute') then
  raise exception 'excess privilege';
 end if;
 -- The scope that reaches billing is the whole answer: a suspended membership reads nothing.
 update core.organization_members set status='suspended';
 set local role authenticated;
 if api.bifurcate_resource_tree()->'organizations'<>'[]' then raise exception 'suspended member read'; end if;
 reset role;
 perform set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000001","session_id":"20000000-0000-4000-8000-000000000001"}',true);
 set local role authenticated;
 begin
  perform api.bifurcate_resource_tree();
  raise exception 'revoked session accepted';
 exception when insufficient_privilege then null;
 end;
end$$;
rollback;
