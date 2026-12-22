begin;
insert into payment.software_sandbox_bills(id,tenant,payer,merchant,revision,provider,mode,amount_minor,expires_at)
values('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','t','p','m','1','stripe','one_off',100,now()+interval '1 day');
set local role payment_pgrst;
do $$
declare i uuid:='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
begin
 if has_table_privilege(current_user,'payment.software_sandbox_bills','INSERT,UPDATE,SELECT') then raise exception 'direct table access'; end if;
 if payment_api.software_sandbox_reserve('other','p',i,'m','stripe')<>'{}'::jsonb or
 payment_api.software_sandbox_reserve('t','other',i,'m','stripe')<>'{}'::jsonb or
 payment_api.software_sandbox_reserve('t','p',i,'m','paypal')<>'{}'::jsonb then raise exception 'scope leak'; end if;
 if payment_api.software_sandbox_reserve('t','p',i,'m','stripe')->>'amount_minor' is distinct from '100' then raise exception 'reserve'; end if;
 if payment_api.software_sandbox_save('t','p',i,'m','stripe','1','test-id','test-url')->>'saved' is distinct from 'true' then raise exception 'save'; end if;
 if payment_api.software_sandbox_save('t','p',i,'m','stripe','1','other','other')->>'saved' is distinct from 'false' then raise exception 'overwrite'; end if;
 if payment_api.software_sandbox_reserve('t','p',i,'m','stripe')->>'provider_id' is distinct from 'test-id' then raise exception 'replay'; end if;
end $$;
reset role;
update payment.software_sandbox_bills set started_at=now()-interval '11 minutes';
do $$begin
 if payment_api.software_sandbox_reserve('t','p','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','m','stripe')<>'{}'::jsonb then raise exception 'expired'; end if;
end $$;
rollback;
