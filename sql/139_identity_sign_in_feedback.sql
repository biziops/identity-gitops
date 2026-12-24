begin;

-- A failed sign-in has no session, so anyone may report one. A report therefore names a step and an
-- error code, never a person, an address or a device. The note is whatever the person chose to write.
create table core.sign_in_problems (
 report_id uuid primary key,
 reported_at timestamptz not null default clock_timestamp(),
 stage text not null check(stage in ('start','provider','callback','code','password','passkey','session','consent','handoff')),
 code text not null check(code ~ '^[a-z][a-z0-9_]{0,63}$'),
 provider text check(provider ~ '^[a-z]{2,20}$'),
 status integer check(status between 100 and 599),
 site text check(length(site)<=253 and site ~ '^[a-z0-9.-]+$'),
 note text check(length(note) between 1 and 1000)
);
create index sign_in_problems_time on core.sign_in_problems(reported_at);
alter table core.sign_in_problems owner to supabase_admin;
revoke all on core.sign_in_problems from public,anon,authenticated,service_role;

-- True when the report is kept. The page chooses the ID, so a repeated call adds the note, not a row.
create function api.report_sign_in_problem(p_report uuid,p_stage text,p_code text,p_provider text default null,
 p_status integer default null,p_site text default null,p_note text default null)
returns boolean language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare written text:=nullif(btrim(p_note),'');
begin
 delete from core.sign_in_problems where reported_at<clock_timestamp()-interval '90 days';
 update core.sign_in_problems set note=coalesce(note,written)
 where report_id=p_report and reported_at>clock_timestamp()-interval '1 hour';
 if found then return true; end if;
 -- Callers are anonymous, so bound how much an hour can add.
 if (select count(*) from core.sign_in_problems where reported_at>clock_timestamp()-interval '1 hour')>=1000 then
  return false;
 end if;
 insert into core.sign_in_problems(report_id,stage,code,provider,status,site,note)
 values(p_report,p_stage,p_code,p_provider,p_status,lower(p_site),written) on conflict do nothing;
 return found;
end $$;

create function api.admin_sign_in_problems(p_days integer default 7)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare actor uuid:=api.current_user_id(); since timestamptz;
begin
 if actor is null or auth.platform_session_active() is not true or core.is_platform_admin(actor) is not true then
  raise exception 'permission denied' using errcode='42501';
 end if;
 if p_days is null or p_days not between 1 and 90 then raise exception 'invalid days' using errcode='22023'; end if;
 since:=clock_timestamp()-make_interval(days=>p_days);
 return jsonb_build_object('since',since,
  'groups',(select coalesce(jsonb_agg(to_jsonb(g) order by g.reports desc,g.stage,g.code),'[]') from (
    select stage,code,provider,status,site,count(*) reports,count(note) notes,max(reported_at) "lastReportedAt"
    from core.sign_in_problems where reported_at>=since group by stage,code,provider,status,site) g),
  'notes',(select coalesce(jsonb_agg(to_jsonb(n) order by n."reportedAt" desc),'[]') from (
    select reported_at "reportedAt",stage,code,provider,site,note
    from core.sign_in_problems where reported_at>=since and note is not null order by reported_at desc limit 200) n));
end $$;

alter function api.report_sign_in_problem(uuid,text,text,text,integer,text,text) owner to supabase_admin;
alter function api.admin_sign_in_problems(integer) owner to supabase_admin;
revoke all on function api.report_sign_in_problem(uuid,text,text,text,integer,text,text),
 api.admin_sign_in_problems(integer) from public,anon,authenticated,service_role;
grant execute on function api.report_sign_in_problem(uuid,text,text,text,integer,text,text) to anon,authenticated;
grant execute on function api.admin_sign_in_problems(integer) to authenticated;
notify pgrst, 'reload schema';
commit;
