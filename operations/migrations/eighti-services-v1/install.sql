-- Supplier-only. 109 remains a separate owner-controlled upgrade.
begin transaction isolation level serializable;
set local lock_timeout='3s';
set local role re8ch_billing_owner;
do $$
declare
  entry record;
  origin constant text := 'https://eighti.service.re8ch.com';
  ops jsonb;
  row_data jsonb;
  cols integer;
  compatible integer;
  helpers integer;
  approved integer;
  existing integer;
begin
  if current_user <> 're8ch_billing_owner' then raise exception 'wrong role'; end if;
  select count(*),count(*) filter(where
    (attname='interfaces' and atttypid='jsonb'::regtype and attnotnull)
    or (attname='interface_source' and atttypid='text'::regtype and not attnotnull))
  into cols,compatible from pg_attribute where attrelid='billing.services'::regclass
    and not attisdropped and attname in ('interfaces','interface_source');
  select count(*) filter(where proname<>'billing_services_list' or prosrc like '%interface_source%'),
    count(*) filter(where encode(sha256(convert_to(prosrc,'UTF8')),'hex')=
      case oid
        when to_regprocedure('billing.service_interfaces_valid(jsonb)') then '@valid@'
        when to_regprocedure('payment_api.billing_service_interfaces_set(uuid,text[],text,jsonb,text)') then '@setter@'
        when to_regprocedure('payment_api.billing_services_list(uuid,text[])') then '@listing@'
      end)
  into helpers,approved from pg_proc where
    (pronamespace='billing'::regnamespace and proname='service_interfaces_valid')
    or (pronamespace=to_regnamespace('payment_api') and proname in ('billing_service_interfaces_set','billing_services_list'));
  if not ((cols=0 and helpers=0 and approved=0)
      or (cols=2 and compatible=2 and helpers=3 and approved=3)) then
    raise exception 'partial or incompatible interface migration';
  end if;
  select count(*) into existing from billing.services
    where service_ref in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1');
  if existing=1 or (existing=2 and (select count(*) from billing.price_versions
    where service_ref in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1'))<>2) then
    raise exception 'partial 8i installation';
  end if;
  for entry in select * from (values
@entries@
  ) as services(ref,title,path,summary)
  loop
    ops:=jsonb_build_array(jsonb_build_object('method','GET','path',entry.path,'summary',entry.summary));
    if existing=0 then
      if cols=0 then
        insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,
          endpoint_ref,pricing_mode,lifecycle,provider_healthy)
          values(entry.ref,'8iops','software',entry.title,entry.summary,
            origin||entry.path,'metered','paused',false);
      else
        insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,
          endpoint_ref,pricing_mode,lifecycle,provider_healthy,interfaces)
          values(entry.ref,'8iops','software',entry.title,entry.summary,
            origin||entry.path,'metered','paused',false,ops);
      end if;
    end if;
    select to_jsonb(s) into strict row_data from billing.services s
      where service_ref=entry.ref and owner_tenant_ref='8iops' and service_kind='software'
        and name=entry.title and description=entry.summary and pricing_mode='metered'
        and endpoint_ref=origin||entry.path and lifecycle='paused' and not provider_healthy for update;
    if cols=2 and row_data->'interfaces' is distinct from ops
       and not (existing=2 and row_data->'interfaces'='[]'::jsonb) then
      raise exception 'conflicting service interfaces';
    end if;
  end loop;
end $$;
@tariff@
commit;
