begin isolation level serializable;
-- Run in a disposable or rolled-back serializable transaction with the HOTCHECK unit.
do $$
declare actor uuid:=gen_random_uuid(); a uuid; issuer uuid; p jsonb; cursor_id text:='start'; n int:=0;
begin
 select id into strict issuer from billing.accounts where owner_kind='system' and owner_ref='issuance' and unit='HOTCHECK';
 insert into billing.accounts(owner_kind,owner_ref,unit) values('personal',actor::text,'HOTCHECK') returning id into a;
 for i in 1..41 loop
  perform billing.gnc_post('adjustment','hotcheck:'||a||':test:'||i,issuer,a,1);
 end loop;
 loop
  p:=payment_api.credit_journal_page(actor,'{}',a,'available',cursor_id);
  if (p#>>'{items,0,balance}')::bigint is distinct from 41-n then raise exception 'cursor discontinuity'; end if;
  n:=n+jsonb_array_length(p->'items');
  cursor_id:=p->>'next';exit when cursor_id is null;
 end loop;
 if n<>41 then raise exception 'page count'; end if;
 begin
  perform payment_api.credit_journal_page(gen_random_uuid(),'{}',a,'available','start');
  raise exception 'cross-user journal';
 exception when insufficient_privilege then null; end;
end $$;
rollback;
