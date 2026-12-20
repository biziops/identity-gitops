begin transaction isolation level serializable;

do $$
declare v_actor uuid:='00000000-0000-4000-8000-000000000109'; v_list jsonb; v_row jsonb;
begin
  insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode)
    values('org-iface/example','org-iface','software','Example','https://example.apps.re8ch.com','metered');

  perform payment_api.billing_service_interfaces_set(v_actor,array['org-iface'],'org-iface/example',
    '[{"method":"GET","path":"/v1/items","summary":"List items"},{"method":"POST","path":"/v1/items/{id}/run"}]'::jsonb,
    'https://example.apps.re8ch.com/openapi.json');

  v_list:=payment_api.billing_services_list(v_actor,array['org-other']);
  select e into v_row from jsonb_array_elements(v_list->'items') e where e->>'service_ref'='org-iface/example';
  if jsonb_array_length(v_row->'interfaces')<>2 or v_row->>'interface_source'<>'https://example.apps.re8ch.com/openapi.json'
    or (v_row->>'can_manage')::boolean then
    raise exception 'declared interfaces are not listed for other organizations';
  end if;

  begin
    perform payment_api.billing_service_interfaces_set(v_actor,array['org-other'],'org-iface/example','[]'::jsonb,null);
    raise exception 'another organization changed the declaration';
  exception when raise_exception then
    if sqlerrm<>'service owner access denied' then raise; end if;
  end;

  begin
    perform payment_api.billing_service_interfaces_set(v_actor,array['org-iface'],'org-iface/example',
      '[{"method":"TRACE","path":"/v1/items"}]'::jsonb,null);
    raise exception 'an unsupported method was accepted';
  exception when raise_exception then
    if sqlerrm<>'invalid interface declaration' then raise; end if;
  end;

  begin
    perform payment_api.billing_service_interfaces_set(v_actor,array['org-iface'],'org-iface/example',
      '[{"method":"GET","path":"v1/no-slash"}]'::jsonb,null);
    raise exception 'a relative path was accepted';
  exception when raise_exception then
    if sqlerrm<>'invalid interface declaration' then raise; end if;
  end;

  begin
    perform payment_api.billing_service_interfaces_set(v_actor,array['org-iface'],'org-iface/example',
      '[{"method":"GET","path":"/a"},{"method":"GET","path":"/a"}]'::jsonb,null);
    raise exception 'a duplicate operation was accepted';
  exception when raise_exception then
    if sqlerrm<>'invalid interface declaration' then raise; end if;
  end;

  begin
    perform payment_api.billing_service_interfaces_set(v_actor,array['org-iface'],'org-iface/example','[]'::jsonb,'http://plain.example');
    raise exception 'a non-https source was accepted';
  exception when check_violation then null;
  end;

  perform payment_api.billing_service_interfaces_set(v_actor,array['org-iface'],'org-iface/example',null,null);
  if (select interfaces from billing.services where service_ref='org-iface/example')<>'[]'::jsonb then
    raise exception 'clearing the declaration failed';
  end if;
end $$;

rollback;
