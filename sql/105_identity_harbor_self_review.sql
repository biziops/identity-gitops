begin;
set local lock_timeout='3s';
set local statement_timeout='20s';

-- Drop only the old separation-of-duties check, preserving pending requests.
do $$
declare rule_name name;
begin
 select conname into strict rule_name from pg_constraint
 where conrelid='core.harbor_requests'::regclass and contype='c'
   and pg_get_expr(conbin,conrelid)='(reviewer <> applicant)';
 execute format('alter table core.harbor_requests drop constraint %I',rule_name);
end $$;

create or replace function api.harbor_membership(p_action text, p_user text default null, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();
 manager boolean:=core.harbor_eligible(actor,true);
 rec core.harbor_requests%rowtype;
 result jsonb;
begin
 if current_setting('request.jwt.claims',true)::jsonb->>'role' is distinct from 'authenticated'
   or core.can_access_tenant_resources(actor,'re8ch') is not true
   or not core.harbor_eligible(actor,false) then
   raise insufficient_privilege;
 end if;
 if p_action='confirm' and manager and p_request is null and p_user ~ '^[A-Za-z0-9_.@+-]{1,128}$' then
   -- Both calls share the transaction. Failed step-up rolls back the request.
   result := api.harbor_membership('request',p_user,null);
   if result->>'state'<>'pending' then return result; end if;
   return api.harbor_membership('approve',null,(result->>'id')::uuid);
 elsif p_action='mine' and p_user is null and p_request is null then
   select * into rec from core.harbor_requests where applicant=actor order by requested_at desc,id limit 1;
   if not found then return jsonb_build_object('state','none'); end if;
 elsif p_action='request' and p_user ~ '^[A-Za-z0-9_.@+-]{1,128}$' and p_request is null then
   perform pg_advisory_xact_lock(hashtextextended(actor::text,104));
   update core.harbor_requests set state='expired',completed_at=now()
     where applicant=actor and state in ('pending','approved') and expires_at<=now();
   select * into rec from core.harbor_requests where applicant=actor
     and state in ('pending','approved','executing','unconfirmed') for update;
   if not found then
     insert into core.harbor_requests(applicant,harbor_user) values(actor,p_user) returning * into rec;
     perform pg_notify('re8ch_harbor_inbox','');
   elsif rec.harbor_user<>p_user then
     raise exception 'another request is open' using errcode='23505';
   end if;
 elsif p_action='inbox' and manager and p_user is null and p_request is null then
   select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) into result from
    (select id,applicant,harbor_user,requested_at,expires_at,
      (select email from auth.users u where u.id=applicant) as applicant_email from core.harbor_requests
     where state='pending' and expires_at>now() and applicant<>actor
       and core.harbor_eligible(applicant,false) order by requested_at,id limit 100) t;
   return jsonb_build_object('project','re8ch','role','developer','pending',result);
 elsif p_action='status' and p_user is null and p_request is not null then
   select * into rec from core.harbor_requests where id=p_request and (manager or applicant=actor);
   if not found then raise insufficient_privilege; end if;
 elsif p_action in ('approve','deny') and manager and p_user is null and p_request is not null then
   perform core.require_admin_step_up();
   select * into rec from core.harbor_requests where id=p_request for update;
   if not found or not core.harbor_eligible(actor,true) or rec.state<>'pending' or rec.expires_at<=clock_timestamp()
      or not core.harbor_eligible(rec.applicant,false) then raise insufficient_privilege; end if;
   update core.harbor_requests set reviewer=actor,reviewed_at=now(),
     state=case when p_action='approve' then 'approved' else 'denied' end,
     expires_at=least(expires_at,now()+interval '10 minutes')
     where id=p_request returning * into rec;
   if p_action='approve' then perform pg_notify('re8ch_harbor_approved',''); end if;
 else raise insufficient_privilege;
 end if;
 if rec.expires_at<=now() and rec.state in ('pending','approved') then rec.state:='expired'; end if;
 return to_jsonb(rec)||jsonb_build_object('project','re8ch','role','developer');
end $$;
alter function api.harbor_membership(text,text,uuid) owner to supabase_admin;
revoke all on function api.harbor_membership(text,text,uuid) from public,anon,service_role;
grant execute on function api.harbor_membership(text,text,uuid) to authenticated;

notify pgrst,'reload schema';
commit;
