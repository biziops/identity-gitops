begin;
-- Fixture provisioning only. Migration 125 limits the real event writer to approved claims.
grant execute on function payment_api.software_access_bind(text,text,text,text,text,text,text,bigint,text,text,integer,text) to software_event_writer;
set local role software_event_writer;
do $$
declare
 t timestamptz:=now();
 s timestamptz:=t-interval '1 day';
 e timestamptz:=t+interval '1 day';
begin
 perform payment_api.software_access_bind('stripe','m','sub','acme','alice','software','pro',100,'USD','cus',1,'price_sample');
 assert payment_api.software_access_bind('stripe','m','sub','acme','alice','software','pro',100,'USD','cus',1,'price_sample')->>'result'='replay';
 begin
  perform payment_api.software_access_bind('stripe','m','sub','other','alice','software','pro',100,'USD','cus',1,'price_sample');
  assert false;
 exception when raise_exception then assert sqlerrm='conflicting subscription binding'; end;
 perform payment_api.software_access_event('stripe','m','sub','first','paid','c0',s-interval '1 month',s,100,'USD');
 perform payment_api.software_access_event('stripe','m','sub','retry','failed','c1',s,e,0,'USD');
end $$;
set local role payment_pgrst;
do $$begin
 assert payment_api.software_access('acme','alice','software','pro')='{"allowed":false}'::jsonb;
 assert not has_function_privilege(current_user,'payment_api.software_access_event(text,text,text,text,text,text,timestamptz,timestamptz,bigint,text)','execute');
 assert not has_table_privilege(current_user,'payment.software_access_events','SELECT,INSERT,UPDATE');
end $$;
set local role software_event_writer;
do $$
declare s timestamptz:=now()-interval '1 day'; e timestamptz:=now()+interval '1 day';
begin
 perform payment_api.software_access_event('stripe','m','sub','renew','paid','c1',s,e,100,'USD');
 assert payment_api.software_access_event('stripe','m','sub','renew','paid','c1',s,e,100,'USD')->>'result'='replay';
 assert payment_api.software_access_binding('stripe','m',null,'c1')->>'customer'='cus';
 assert payment_api.software_access_binding('stripe','m','sub','')->>'provider_plan'='price_sample';
 begin
  perform payment_api.software_access_event('stripe','m','sub','duplicate','paid','c1',s,e,100,'USD');
  assert false;
 exception when unique_violation then null; end;
 assert payment_api.software_access_binding('stripe','other',null,'c1')='{}'::jsonb;
 begin
  perform payment_api.software_access_event('stripe','m','sub','renew','paid','changed',s,e,100,'USD');
  assert false;
 exception when raise_exception then assert sqlerrm='conflicting software event replay'; end;
 begin
  perform payment_api.software_access_event('stripe','m','sub','wrong','paid','c2',s,e,99,'USD');
  assert false;
 exception when raise_exception then assert sqlerrm='software access event does not match binding'; end;
 perform payment_api.software_access_event('stripe','m','sub','r1','refunded','c1',s,e,20,'USD');
 perform payment_api.software_access_event('stripe','m','sub','scheduled','cancelled','',s,e,0,'USD');
end $$;
set local role payment_pgrst;
do $$begin
 assert payment_api.software_access('acme','alice','software','pro')='{"allowed":true}'::jsonb;
 assert payment_api.software_access('other','alice','software','pro')='{"allowed":false}'::jsonb;
 assert payment_api.software_access('acme','bob','software','pro')='{"allowed":false}'::jsonb;
 assert payment_api.software_access('acme','alice','software','enterprise')='{"allowed":false}'::jsonb;
end $$;
set local role software_event_writer;
do $$
declare s timestamptz:=now()-interval '1 day'; e timestamptz:=now()+interval '1 day';
begin
 perform payment_api.software_access_event('stripe','m','sub','r2','refunded','c1',s,e,80,'USD');
 perform payment_api.software_access_bind('paypal','m','sub','acme','alice','software','pro',100,'USD','pp',1,'P-SAMPLE');
 perform payment_api.software_access_event('paypal','m','sub','cancel','cancelled','',s,now(),0,'USD');
 perform payment_api.software_access_event('paypal','m','sub','late','paid','c1',s,e,100,'USD');
end $$;
set local role payment_pgrst;
do $$begin
 assert payment_api.software_access('acme','alice','software','pro')='{"allowed":false}'::jsonb;
end $$;
rollback;
