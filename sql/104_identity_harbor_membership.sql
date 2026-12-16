begin;
set local lock_timeout='3s';
set local statement_timeout='20s';

-- The native effect is constant: create a Developer membership in private
-- project re8ch (31). No client-supplied tenant, role, URL or actor.
create table core.harbor_requests (
  id uuid primary key default gen_random_uuid(),
  applicant uuid not null,
  harbor_user text not null check (harbor_user ~ '^[A-Za-z0-9_.@+-]{1,128}$'),
  requested_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours',
  state text not null default 'pending' check (state in
    ('pending','approved','denied','expired','executing','verified','conflict','unconfirmed','invalid')),
  reviewer uuid check (reviewer <> applicant),
  reviewed_at timestamptz,
  claimed_at timestamptz,
  completed_at timestamptz,
  member_id bigint check (member_id > 0),
  check ((state='verified') = (member_id is not null))
);
alter table core.harbor_requests owner to supabase_admin;
alter table core.harbor_requests enable row level security;
revoke all on core.harbor_requests from public, anon, authenticated, service_role;
create unique index harbor_open_request on core.harbor_requests(applicant)
  where state in ('pending','approved','executing','unconfirmed');

create function core.harbor_eligible(subject uuid, manager boolean)
returns boolean language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select exists (
   select from core.organization_members m join core.organizations o using(tenant_ref)
   join auth.users u on u.id=m.user_id
   where m.tenant_ref='re8ch' and m.user_id=subject and m.status='active'
     and o.status='active' and u.deleted_at is null and u.email_confirmed_at is not null
     and (u.banned_until is null or u.banned_until < now())
     and (not manager or m.role in ('owner','admin'))
 )
$$;
alter function core.harbor_eligible(uuid,boolean) owner to supabase_admin;
revoke all on function core.harbor_eligible(uuid,boolean) from public,anon,authenticated,service_role;

create function api.harbor_membership(p_action text, p_user text default null, p_request uuid default null)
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
 if p_action='mine' and p_user is null and p_request is null then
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
   if not found or rec.applicant=actor or rec.state<>'pending' or rec.expires_at<=clock_timestamp()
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

-- Internal SQL only. Bind EXECUTE to the approved provider principal separately.
-- An interrupted native write must be reconciled by reads, never resubmitted.
create function core.harbor_dispatch(p_id uuid, p_action text, p_member bigint default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare r core.harbor_requests%rowtype;
begin
 if p_action='queue' and p_id is null and p_member is null then
   return coalesce((select jsonb_agg(id) from
     (select id from core.harbor_requests where state='approved' and expires_at>now()
      order by reviewed_at,id) q),'[]'::jsonb);
 end if;
 select * into r from core.harbor_requests where id=p_id for update;
 if not found then raise insufficient_privilege; end if;
 if p_action in ('inspect','claim') and r.state='approved' and p_member is null then
   if r.expires_at<=clock_timestamp() or not core.harbor_eligible(r.applicant,false)
      or not core.harbor_eligible(r.reviewer,true) then
     update core.harbor_requests set state='invalid',completed_at=now() where id=p_id;
     return null;
   end if;
   if p_action='claim' then
     update core.harbor_requests set state='executing',claimed_at=now() where id=p_id;
   end if;
 elsif p_action='readback' and r.state in ('executing','unconfirmed') and p_member is null then
   null;
 elsif (p_action in ('unconfirmed','conflict','verified') and r.state='executing')
    or (p_action='verified' and r.state='unconfirmed') then
   update core.harbor_requests set state=p_action,member_id=p_member,completed_at=now() where id=p_id;
   return jsonb_build_object('state',p_action);
 else raise insufficient_privilege;
 end if;
 return jsonb_build_object('applicant',r.applicant,'user',r.harbor_user,'id',r.id,
   'expires',extract(epoch from r.expires_at));
end $$;
alter function core.harbor_dispatch(uuid,text,bigint) owner to supabase_admin;
revoke all on function core.harbor_dispatch(uuid,text,bigint) from public,anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
