-- Isolated empty PostgreSQL database only.
\ir 114_identity_agent_enrollment.sql
\ir ../121_identity_node_device.sql

create function pg_temp.act(who uuid) returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',who)::text,true)
$$;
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
declare
 neo uuid:=gen_random_uuid(); boss uuid:=gen_random_uuid(); node uuid; r jsonb; code text; c text;
 pk text:=repeat('B',42)||'E'; h text:=repeat('1',64);
begin
 if has_function_privilege('anon','api.node_key_request(text,text,text)','execute')
 or has_function_privilege('authenticated','api.node_key_identity(text)','execute')
 or has_function_privilege('service_role','api.node_key_review(text,text,boolean)','execute')
 or has_table_privilege('service_role','core.node_devices','select') then raise exception 'excess privilege'; end if;
 insert into auth.users(id) values(neo),(boss);
 insert into core.organizations values('admin','system','active') on conflict do nothing;
 insert into core.organization_members(user_id,tenant_ref,role) values(neo,'re8ch','member'),(boss,'re8ch','owner'),(boss,'admin','owner');

 r:=api.node_key_request(pk,'  Neo''s Mac ','macos'); node:=(r->>'nodeId')::uuid; code:=r->>'userCode';
 if code !~ '^[BCDFGHJKLMNPQRST]{8}$' then raise exception 'code %',code; end if;
 perform pg_temp.refused(format('select api.node_key_request(%L,%L,%L)',repeat('C',42)||'E',E'two\nlines','macos'),'23514');
 if api.node_key_challenge(node)->>'state'<>'pending' then raise exception 'pending'; end if;

 perform pg_temp.act(neo);
 perform set_config('fixture.session','ended',true);
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','re8ch',code),'42501');
 perform set_config('fixture.session','active',true);
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','elsewhere',code),'42501');
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','re8ch','BBBBBBBB'),'P0002');
 if api.node_key_review('re8ch',code,false)->>'name'<>'Neo''s Mac' or api.node_key_challenge(node)->>'state'<>'pending' then
  raise exception 'a preview approved the node'; end if;
 perform pg_temp.act(boss);
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','admin',code),'42501');
 perform pg_temp.act(neo);
 perform api.node_key_review('re8ch',code,true);
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','re8ch',code),'P0002');

 c:=api.node_key_challenge(node)->>'challenge';
 if c is null or api.node_key_challenge(node)->>'challenge'<>c then raise exception 'challenge changed'; end if;
 if api.node_key_lookup(node,c)->>'publicKey'<>pk or api.node_key_lookup(node,c||'x') is not null then raise exception 'lookup'; end if;
 if api.node_key_exchange(node,c,pk,h) is null or api.node_key_exchange(node,c,pk,h) is not null then raise exception 'exchange replay'; end if;
 r:=api.node_key_identity(h);
 if r->>'userId'<>neo::text or r->>'organizationRef'<>'re8ch' or r->>'audience'<>'8i-node' then raise exception 'identity %',r; end if;

 -- A suspended membership ends the token at once, and a new membership does not revive it.
 update core.organization_members set status='suspended' where user_id=neo;
 if api.node_key_identity(h) is not null or api.node_key_challenge(node)->>'state'<>'suspended' then raise exception 'suspended'; end if;
 update core.organization_members set status='active' where user_id=neo;
 update core.node_devices set expires_at=now()-interval '1 second' where node_id=node;
 if api.node_key_identity(h) is not null then raise exception 'expired token'; end if;
 update core.node_devices set expires_at=now()+interval '1 hour' where node_id=node;
 update core.organization_members set updated_at=now()+interval '1 second' where user_id=neo;
 if api.node_key_identity(h) is not null then raise exception 'new membership revived the node'; end if;
 update core.organization_members set updated_at=(select member_generation from core.node_devices where node_id=node) where user_id=neo;

 perform pg_temp.act(boss);
 perform pg_temp.refused(format('select api.node_key_revoke(%L)',node),'42501');
 perform pg_temp.act(neo);
 perform api.node_key_revoke(node);
 if api.node_key_identity(h) is not null or api.node_key_challenge(node)->>'state'<>'gone' then raise exception 'revoked'; end if;

 -- Leaving from the computer has the same effect as revoking.
 r:=api.node_key_request(repeat('D',42)||'E','Second','macos'); node:=(r->>'nodeId')::uuid;
 perform api.node_key_review('re8ch',r->>'userCode',true);
 perform api.node_key_exchange(node,api.node_key_challenge(node)->>'challenge',repeat('D',42)||'E',h);
 if api.node_key_leave(h)->>'state'<>'revoked' or api.node_key_challenge(node)->>'state'<>'gone' then raise exception 'leave'; end if;

 -- An idle node expires, and an unapproved code expires.
 r:=api.node_key_request(repeat('F',42)||'E','Third','macos'); node:=(r->>'nodeId')::uuid;
 perform api.node_key_review('re8ch',r->>'userCode',true);
 update core.node_devices set valid_until=now()-interval '1 second' where node_id=node;
 if api.node_key_challenge(node)->>'state'<>'gone' then raise exception 'idle'; end if;
 r:=api.node_key_request(repeat('G',42)||'E','Fourth','macos');
 update core.node_devices set code_deadline=now()-interval '1 second' where node_id=(r->>'nodeId')::uuid;
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','re8ch',r->>'userCode'),'P0002');

 for i in 1..10 loop
  r:=api.node_key_request(lpad(i::text,42,'H')||'E','Many','linux');
  perform api.node_key_review('re8ch',r->>'userCode',true);
 end loop;
 r:=api.node_key_request(repeat('J',42)||'E','Eleventh','linux');
 perform pg_temp.refused(format('select api.node_key_review(%L,%L,true)','re8ch',r->>'userCode'),'54000');
end $$;
