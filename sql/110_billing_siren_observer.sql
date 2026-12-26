-- Apply to re8ch_billing after 109. Registration alone never permits sales.
begin transaction isolation level serializable;
set local lock_timeout='3s';
set local role re8ch_billing_owner;

do $$
declare
  ref constant text := 'siren-observer/observability.v1';
  endpoint constant text := 'https://siren.service.re8ch.com';
  ops constant jsonb := '[
    {"method":"POST","path":"/v1/panel","summary":"Read an authorized Siren dashboard panel"},
    {"method":"POST","path":"/v1/correlation","summary":"Compare two authorized Siren signals over time"}
  ]';
begin
  insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,
    endpoint_ref,pricing_mode,lifecycle,interfaces,interface_source)
  values(ref,'siren-observer','software','Siren Observer',
    'Observability dashboards and signal correlation for authorized instances.',
    endpoint,'metered','paused',ops,endpoint||'/openapi.json')
  on conflict(service_ref) do nothing;

  if not exists(select from billing.services where service_ref=ref and owner_tenant_ref='siren-observer'
    and service_kind='software' and pricing_mode='metered' and endpoint_ref=endpoint
    and interfaces=ops and interface_source=endpoint||'/openapi.json' and lifecycle<>'retired') then
    raise exception 'Siren service registration conflict';
  end if;
end $$;
commit;
