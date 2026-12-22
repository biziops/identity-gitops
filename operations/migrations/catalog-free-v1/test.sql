insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,lifecycle)
values ('demo','team','software','Demo','test','fixed','paused'),
       ('paid','team','software','Paid','test','fixed','paused'),
       ('platform','team','platform','Platform','test','fixed','paused');
do $$
declare actor uuid := gen_random_uuid(); img text := 'registry/team/demo@sha256:'||repeat('b',64);
begin
  if has_function_privilege('dbrole_readonly','payment_api.billing_service_workload_health(uuid,text[],text,text,text,text,bigint)','EXECUTE')
    then raise exception 'unexpected grant'; end if;
  perform payment_api.billing_service_publish_price(actor,array['team'],'paid',500,'[]','prior');
  begin
    perform payment_api.billing_service_publish_price(actor,array['team'],'platform',0,'[]','test',true);
    raise exception 'platform price zero accepted';
  exception when others then if sqlerrm<>'free price requires unpublished fixed software' then raise; end if; end;
  perform payment_api.billing_service_publish_price(actor,array['team'],'demo',0,'[]','test');
  begin
    insert into billing.price_components select id,'unit','item',1,10 from billing.price_versions where service_ref='demo';
    raise exception 'mixed free and paid components';
  exception when others then if sqlerrm<>'free software cannot have metered components' then raise; end if; end;
  begin
    perform payment_api.billing_service_publish(actor,array['team'],'demo','published');
    raise exception 'no evidence accepted';
  exception when others then if sqlerrm<>'published service requires verified healthy resources' then raise; end if; end;
  set local role payment_app_rw;
  begin
    perform payment_api.billing_service_workload_health(actor,array['other'],'demo','team','demo',img,1);
    raise exception 'tenant isolation failed';
  exception when others then if sqlerrm<>'service owner access denied' then raise; end if; end;
  perform payment_api.billing_service_workload_health(actor,array['team'],'demo','team','demo',img,1);
  perform payment_api.billing_service_publish(actor,array['team'],'demo','published');
  reset role;
  if not exists(select from billing.services where service_ref='demo' and lifecycle='published' and provider_healthy)
    then raise exception 'publish failed'; end if;
  update billing.workload_health set verified_at=now()-interval '1 hour';
  begin
    perform payment_api.billing_service_publish(actor,array['team'],'demo','published');
    raise exception 'stale evidence accepted';
  exception when others then if sqlerrm<>'fresh workload verification required' then raise; end if; end;
  if not exists(select from billing.price_versions where service_ref='paid' and fixed_amount_minor=500)
    then raise exception 'paid regression'; end if;
end $$;
