begin;

do $$
declare v_catalog jsonb;
begin
  select public.tenant_service_catalog() into v_catalog;
  if not exists(select 1 from jsonb_array_elements(v_catalog) item
    where item->>'serviceClass'='application.ledger.v1'
      and item->>'adapter'='existing-ledger-access'
      and item->'plans' @> '["managed-access"]'::jsonb
      and item->'bindingTypes' @> '["endpoint:oauth"]'::jsonb) then
    raise exception 'Ledger identity service class is not published';
  end if;
end $$;

rollback;
