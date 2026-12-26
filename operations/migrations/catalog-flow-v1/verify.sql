do $test$
declare doc jsonb; org text;
begin
 foreach org in array array['admin','re8ch','8iops','nonmember-flow-check'] loop
   doc:=payment_api.billing_wallets(gen_random_uuid(),array[org])->'organizationFlow';
   if doc is null or exists(
     select from jsonb_array_elements((doc->'contracts')||(doc->'transfers')) x
     where org not in (x->>'payer',x->>'payee')
   ) or exists(
     select from jsonb_array_elements((doc->'dependencies')||(doc->'outstanding')) x
     where org is distinct from x->>'org'
   ) then raise exception 'unscoped flow'; end if;
 end loop;
 if payment_api.billing_wallets(gen_random_uuid(),'{}')->'organizationFlow'
   is distinct from '{"transfers":[],"contracts":[],"dependencies":[],"outstanding":[]}'::jsonb
 then raise exception 'empty membership leak'; end if;
end $test$;
