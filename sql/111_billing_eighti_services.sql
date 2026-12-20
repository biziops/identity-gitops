-- Supplier installation after 109. This transaction confers no access or health status.
begin transaction isolation level serializable;
set local lock_timeout='3s';
set local role re8ch_billing_owner;
do $$
declare
  entry record;
  origin constant text := 'https://eighti.service.re8ch.com';
  ops jsonb;
begin
  for entry in select * from (values
    ('8iops/agent-runtime.v1','8i Agent 运行服务','/v1/agents','List agents visible to the current organization'),
    ('8iops/tool-catalog.v1','8i 工具目录','/v1/catalog','List tools visible to the current organization')
  ) as services(ref,title,path,summary)
  loop
    ops:=jsonb_build_array(jsonb_build_object('method','GET','path',entry.path,'summary',entry.summary));
    insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,
       endpoint_ref,pricing_mode,lifecycle,interfaces)
      values(entry.ref,'8iops','software',entry.title,entry.summary,
        origin||entry.path,'metered','paused',ops)
      on conflict(service_ref) do nothing;
    if not exists(select from billing.services where service_ref=entry.ref and owner_tenant_ref='8iops'
      and service_kind='software' and pricing_mode='metered' and endpoint_ref=origin||entry.path
      and interfaces=ops and lifecycle<>'retired') then
      raise exception '8iops service registration conflict for %',entry.ref;
    end if;
  end loop;
end $$;
commit;
