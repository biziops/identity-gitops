-- Book read RPCs (contracts/book-read.md) on the split fixture: buyer 1 consumed seller 2's model.
\set ON_ERROR_STOP 1
insert into auth.sessions select overlay(id::text placing '1' from 1 for 1)::uuid,id,null from auth.users;
update core.organization_members set status='active';
insert into core.user_active_organizations values ('00000000-0000-4000-8000-000000000001','a');
set role authenticated;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
select set_config('test.buyer',:'buyer_wallet',false) is not null;
do $$
declare acc jsonb; w jsonb; reg jsonb; rep jsonb; tx text; t jsonb; lo timestamptz:=now()-interval '2 days'; hi timestamptz:=now()+interval '1 day';
begin
 acc:=api.book_accounts('personal',lo,hi);
 if acc->>'perspective'<>'participant' then raise exception 'personal scope is not a participant view'; end if;
 select a into w from jsonb_array_elements(acc->'accounts') a where a->>'id'='p:wallet:'||current_setting('test.buyer');
 if w->>'closing' is distinct from (select available_atoms from api.my_wallets()) then
  raise exception 'wallet closing % differs from balance', w->>'closing';
 end if;
 if not exists(select from jsonb_array_elements(acc->'accounts') a where a->>'id'='p:consumption:CREDITS' and (a->>'closing')::numeric>0) then
  raise exception 'consumer does not see consumption';
 end if;
 if exists(select from jsonb_array_elements(acc->'accounts') a where a->>'id' like '%'||'00000000-0000-4000-8000-000000000002'||'%') then
  raise exception 'another party leaked into the participant chart';
 end if;
 rep:=api.book_report('personal','trial',lo,hi);
 if exists(select from jsonb_array_elements(rep->'checks') c where not (c->>'ok')::boolean) or jsonb_array_length(rep->'checks')=0 then
  raise exception 'participant trial balance fails: %',rep->'checks';
 end if;
 rep:=api.book_report('personal','balance',lo,hi);
 if exists(select from jsonb_array_elements(rep->'checks') c where not (c->>'ok')::boolean) then raise exception 'balance does not tie: %',rep; end if;
 rep:=api.book_report('personal','income',lo,hi,'service');
 if not exists(select from jsonb_array_elements(rep->'rows') r where r->>'role'='account' and r->>'name' like '服务消耗 · CREDITS · %') then raise exception 'service pivot lost the model: %',rep->'rows'; end if;
 reg:=api.book_register('personal','p:wallet:'||current_setting('test.buyer'),lo,hi,null,null,2);
 if (reg->>'count')::int<3 or reg->>'next' is null or jsonb_array_length(reg->'items')<>2 then raise exception 'register paging: %',reg; end if;
 if reg->'items'->0->>'balance' is distinct from w->>'closing' then raise exception 'running balance does not end at closing'; end if;
 if (api.book_register('personal','p:wallet:'||current_setting('test.buyer'),lo,hi,null,reg->>'next',2)->'items'->0->>'split')
    >= (reg->'items'->1->>'split') and (api.book_register('personal','p:wallet:'||current_setting('test.buyer'),lo,hi,null,reg->>'next',2)->'items'->0->>'posted')
    = (reg->'items'->1->>'posted') then raise exception 'cursor repeated a row'; end if;
 reg:=api.book_register('personal',null,lo,hi,'{"kinds":["settle"]}',null,50);
 if (reg->>'count')::int=0 or exists(select from jsonb_array_elements(reg->'items') i where i->>'kind'<>'settle') then raise exception 'kind filter'; end if;
 tx:=reg->'items'->0->>'tx';
 t:=api.book_transaction('personal',tx);
 if t->'evidence'->>'meter' is null or not exists(select from jsonb_array_elements(t->'splits') s where not (s->>'visible')::boolean and s->'account'->>'id' is null) then
  raise exception 'transaction detail lacks evidence or hides nothing: %',t;
 end if;
 begin perform api.book_accounts('distributor',lo,hi); raise exception 'member read the distributor book';
 exception when insufficient_privilege then null; end;
 begin perform api.book_accounts('everyone',lo,hi); raise exception 'unknown scope accepted';
 exception when invalid_parameter_value then null; end;
 begin perform api.book_register('personal','p:wallet:'||current_setting('test.buyer'),lo,hi,null,'x',50); raise exception 'bad cursor accepted';
 exception when invalid_parameter_value then null; end;
 acc:=api.book_accounts('organization',lo,hi);
 if acc->'scope'->>'ref'<>'a' then raise exception 'organization scope did not follow the active organization'; end if;
 reg:=api.book_quotas('personal');
 if (reg->>'count')::int<1 or exists(select from jsonb_array_elements(reg->'items') i where i->>'side'<>'consumer' or i->>'account' not like 'p:quota:%')
  then raise exception 'consumer quota list: %',reg; end if;
 if (api.book_quotas('personal','{"side":"provider"}')->>'count')::int<>0 then raise exception 'buyer listed as provider'; end if;
 if (api.book_quotas('personal','{"q":"no-such-resource"}')->>'count')::int<>0 then raise exception 'quota search ignored'; end if;
 begin perform api.book_quotas('personal','{"state":"bogus"}'); raise exception 'bad quota state accepted';
 exception when invalid_parameter_value then null; end;
end $$;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002"}';
do $$
declare acc jsonb; lo timestamptz:=now()-interval '2 days'; hi timestamptz:=now()+interval '1 day'; tx text;
begin
 acc:=api.book_accounts('personal',lo,hi);
 if not exists(select from jsonb_array_elements(acc->'accounts') a where a->>'id'='p:income:CREDITS' and (a->>'closing')::numeric<0) then
  raise exception 'provider does not see service income: %',acc;
 end if;
 if exists(select from jsonb_array_elements(acc->'accounts') a where a->>'id' like 'p:quota:%') then
  raise exception 'provider sees the consumer quota';
 end if;
 acc:=api.book_quotas('personal');
 if (acc->>'count')::int<1 or exists(select from jsonb_array_elements(acc->'items') i where i->>'side'<>'provider' or i->'account'<>'null'::jsonb)
  then raise exception 'provider quota list: %',acc; end if;
end $$;
reset role;
insert into core.organizations values ('re8ch','active','RE8CH') on conflict do nothing;
insert into core.organization_members values ('00000000-0000-4000-8000-000000000002','re8ch','active','owner');
delete from core.user_active_organizations where user_id='00000000-0000-4000-8000-000000000002';
insert into core.user_active_organizations values ('00000000-0000-4000-8000-000000000002','re8ch');
set role authenticated;
do $$
declare rep jsonb; lo timestamptz:=now()-interval '2 days'; hi timestamptz:=now()+interval '1 day';
begin
 if api.book_accounts('distributor',lo,hi)->>'perspective'<>'distributor' then raise exception 'distributor scope'; end if;
 rep:=api.book_report('distributor','trial',lo,hi);
 if jsonb_array_length(rep->'checks')=0 or exists(select from jsonb_array_elements(rep->'checks') c where not (c->>'ok')::boolean) then
  raise exception 'distributor trial balance fails: %',rep->'checks';
 end if;
 begin perform api.book_report('distributor','cash',lo,hi); raise exception 'cash report returned';
 exception when feature_not_supported then null; end;
end $$;
reset role;
select 'book reads ok';
