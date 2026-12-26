insert into auth.sessions values ('10000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000001',null),
 ('10000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000002',null);
insert into auth.users values('00000000-0000-4000-8000-000000000001');
insert into core.organizations(tenant_ref,display_name,identity_ref) values ('a','A','a'),('b','B','b');
insert into core.organization_members(tenant_ref,user_id,role) select 'a',id,'member' from auth.users;
set role authenticated;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
do $$begin
 if (select array_agg(tenant_ref) from api.my_organizations()) is distinct from array['a'] then raise exception 'org isolation';end if;
 if has_schema_privilege(current_user,'payment_api','usage') then raise exception 'untrusted caller';end if;
end$$;
reset role;
set role installer;
begin isolation level serializable;
insert into billing.platform_fee_versions values(now(),0);
do $$
declare buyer uuid:='00000000-0000-4000-8000-000000000001'; seller uuid:='00000000-0000-4000-8000-000000000002'; issuance uuid; wallet uuid; provider uuid; model uuid; quota uuid; measurement uuid; result jsonb;
begin
 insert into billing.accounts(owner_kind,owner_ref,unit) values('system','issuance','CREDITS') returning id into issuance;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('personal',buyer::text,'CREDITS') returning id into wallet;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('personal',seller::text,'CREDITS') returning id into provider;
 perform billing.gnc_post('purchase','fixture-credit',issuance,wallet,100);
 model:=(payment_api.bifurcate_model_register(seller,'{}',provider,'Calculator','1','app.calc','call',1,10,true)->>'id')::uuid;
 quota:=(payment_api.bifurcate_quota_create(buyer,'{}',model,wallet,'calc',5,now()-interval '1 day',now()+interval '1 day',true,50,'test-reserve')->>'id')::uuid;
 for i in 1..2 loop
 measurement:=(payment_api.bifurcate_measurement_record(buyer,'{}',quota,'example',2,now()-interval '1 minute',now(),repeat('a',64))->>'id')::uuid;
 perform payment_api.bifurcate_measurement_settle(buyer,'{}',measurement);
 perform payment_api.bifurcate_measurement_settle(buyer,'{}',measurement);
 if (select count(*) from billing.gnc_transfer_refs where source_ref='measurement:'||measurement||':provider')<>1 then raise exception 'settlement replay trace missing or duplicated'; end if;
 perform payment_api.bifurcate_measurement_refund(seller,'{}',measurement,5,'test-refund');
 end loop;
 perform payment_api.bifurcate_quota_close(buyer,'{}',quota);
 result:=payment_api.bifurcate_quota_reconcile(buyer,'{}',quota);
 if (result->>'balanced')::boolean is distinct from true then raise exception 'reconciliation mismatch %',result; end if;
 if (result->>'escrow_difference')::bigint is distinct from 0 or billing.gnc_balance(wallet)<>85 or billing.gnc_balance(provider)<>15 then raise exception 'unexpected balances %',result;end if;
 begin
 perform payment_api.credit_journal_page(seller,'{}',wallet,'available','start');
 raise exception 'foreign read allowed';
 exception when insufficient_privilege then null;
 end;
end$$;
commit;
reset role;
