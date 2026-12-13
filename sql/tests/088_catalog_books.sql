-- Read-only acceptance against a populated customer book.
begin read only;
do $test$
declare doc jsonb; a record; expected int; actual int;
begin
 doc:=payment_api.billing_wallets(gen_random_uuid(),'{}');
 if doc->'wallets'<>'[]' or doc->'journal'<>'[]' or doc->'services'<>'[]' then
  raise exception 'unexpected data outside memberships';
 end if;
 for a in select distinct owner_ref from billing.accounts where owner_kind='personal' and unit='HOTCHECK' loop
   doc:=payment_api.billing_wallets(a.owner_ref::uuid,'{}');
   if exists(select from jsonb_array_elements(doc->'wallets') w where w->>'ownerRef'<>a.owner_ref)
     or exists(select from jsonb_array_elements(doc->'journal') j where j ?| array['memo','source_ref','ownerRef'])
   then raise exception 'journal exposure'; end if;
   if (doc->>'journalCount')::int<=3000 and exists(
    select from jsonb_array_elements(doc->'wallets') w
    cross join (values ('available','atoms'),('reserved','reserved')) k(section,field)
    where (w->>field)::numeric<>(select coalesce(sum((j->>'delta')::numeric),0)
      from jsonb_array_elements(doc->'journal') j where j->>'wallet'=w->>'id' and j->>'section'=section)
   ) then raise exception 'unreconciled personal book'; end if;
 end loop;
 for a in select distinct owner_tenant_ref org from billing.services loop
  doc:=payment_api.billing_wallets(gen_random_uuid(),array[a.org]);
  select count(*) into expected from billing.services where owner_tenant_ref=a.org and lifecycle='published';
  select count(*) into actual from jsonb_array_elements(doc->'services') s where s->>'category'<>'app';
  if expected<>actual or exists(select from jsonb_array_elements(doc->'services') s where s->>'org'<>a.org)
  then raise exception 'public service scope mismatch'; end if;
 end loop;
end $test$;
rollback;
