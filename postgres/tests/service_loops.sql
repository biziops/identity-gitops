-- Isolated organization wallets. The resource root is a supplier, never a
-- substitute for the consumer's membership. Parentage grants no wallet rights.
begin isolation level serializable;
set local role installer;
insert into billing.platform_fee_versions values(now(),0);
do $$
declare
  issuer uuid; wallet uuid; seller uuid; buyer uuid; model uuid; quota uuid; receipt uuid;
  actor uuid; event record; org text; amounts bigint[]; initial_count int; units int;
begin
  insert into billing.accounts(owner_kind,owner_ref,unit)
    values('system','issuance','CREDITS') returning id into issuer;
  foreach org in array array['admin','re8ch','product','customer'] loop
    insert into billing.accounts(owner_kind,owner_ref,unit)
      values('organization',org,'CREDITS') returning id into wallet;
    if org <> 'admin' then
      perform billing.gnc_post('purchase','fixture-'||org,issuer,wallet,100);
    end if;
  end loop;
  select count(*) into initial_count from billing.gnc_transfer_refs;
  for event in select * from (values
    (1,'root-self','admin','re8ch','compute',10),
    (2,'own-call','re8ch','re8ch','own-method',0),
    (3,'root-product','admin','product','compute',6),
    (4,'upstream','re8ch','product','method',4),
    (5,'subscription','product','customer','product-method',25)
  ) e(seq,key,provider,consumer,service,price) order by seq loop
    actor:=gen_random_uuid();
    units:=case when event.service='compute' then event.price else 1 end;
    select id into strict seller from billing.accounts where owner_kind='organization' and owner_ref=event.provider;
    select id into strict buyer from billing.accounts where owner_kind='organization' and owner_ref=event.consumer;
    model:=(payment_api.bifurcate_model_register(gen_random_uuid(),array[event.provider],seller,
      event.service,'v1','app.fixture',case when event.service='compute' then 'core-hour' else 'call' end,
      1,case when event.service='compute' then 1 else event.price end,event.provider<>event.consumer)->>'id')::uuid;
    begin
      perform payment_api.bifurcate_quota_create(actor,array['admin'],model,buyer,'app:'||model,
        units,now()-interval '1 hour',now()+interval '1 hour',false,event.price,'denied-'||event.key);
      raise exception 'root spent consumer funds';
    exception when insufficient_privilege then null;
    end;
    for attempt in 1..2 loop
      quota:=(payment_api.bifurcate_quota_create(actor,array[event.consumer],model,buyer,'app:'||model,
        units,now()-interval '1 hour',now()+interval '1 hour',false,event.price,'reserve-'||event.key)->>'id')::uuid;
      receipt:=(payment_api.bifurcate_measurement_record(actor,array[event.consumer],quota,
        event.key,units,now()-interval '1 minute',now(),repeat('a',64))->>'id')::uuid;
      perform payment_api.bifurcate_measurement_settle(actor,array[event.consumer],receipt);
    end loop;
    if not exists(select from bifurcate_metering.quotas where id=quota and consumed=units
      and settled_atoms=event.price and billing.gnc_balance(escrow_account)=0) then
      raise exception 'quota did not reconcile: %',event.key;
    end if;
    if event.seq in (2,5) then
      select array_agg(billing.gnc_balance(id) order by array_position(
        array['admin','re8ch','product','customer'],owner_ref)) into amounts
        from billing.accounts where owner_kind='organization';
      if amounts is distinct from (case when event.seq=2 then array[10,90,100,100]
          else array[16,94,115,75] end)::bigint[] then
        raise exception 'incorrect balances %',amounts;
      end if;
      raise notice 'step %: admin, re8ch, product, customer = %',event.seq,amounts;
    end if;
  end loop;
  if (select count(*) from bifurcate_metering.measurements where state='settled')<>5
    or (select count(*) from billing.gnc_transfer_refs)<>initial_count+8
    or exists(select from billing.gnc_transfer_refs where not billing.gnc_transfer_valid(transfer_id))
    or exists(select from gnucash.splits group by tx_guid
              having count(*)<>2 or sum(value_num::numeric/value_denom)<>0) then
    raise exception 'duplicate or unbalanced settlement';
  end if;
end $$;
rollback;
