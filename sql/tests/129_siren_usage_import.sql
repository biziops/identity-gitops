begin;
set local timezone='UTC';
do $$
declare s jsonb; o uuid; ref uuid; start_at timestamptz; change jsonb; first_try jsonb; pid text; link text; channel text; amount bigint;
begin
 assert (select count(*) from fixture)=2;
 assert not has_function_privilege('payment_app_rw','payment_api.import_siren_usage(jsonb)','execute');
 assert not has_function_privilege('software_contract_approver','payment_api.import_siren_usage(jsonb)','execute');
 assert not has_any_column_privilege('software_usage_importer','payment.siren_usage_consents','insert');
 for s in select payload from fixture loop
  o:=(s->>'obligation')::uuid;
  start_at:=(s->>'period_start')::timestamptz;
  begin perform payment_api.import_siren_usage(s); assert false;
  exception when no_data_found then null; end;
  -- Historical verified signature, seeded only by the disposable fixture owner.
  insert into payment.siren_usage_consents
  select (jsonb_populate_record(null::payment.siren_usage_consents,s||
    jsonb_build_object('approved_at',start_at-interval '1 day'))).*;
  if s->>'revision'='siren-monthly-v1' then
   insert into payment.software_contract_approvals
   (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at)
   values('contract-6',repeat('b',64),'buyer-6',s->>'payer','group','customer','stripe',
     'price_1UpcUnIKuwqUGLEpJPOgSpc4',now()+interval '1 day') returning reference into ref;
   perform payment_api.software_access_claim(ref,'stripe','group','customer','price_1UpcUnIKuwqUGLEpJPOgSpc4','sub_abc','cs_live_abc');
   begin perform payment_api.import_siren_usage(s); assert false;
   exception when no_data_found then null; end;
   perform payment_api.software_access_event('stripe','group','sub_abc','evt','paid','charge',
      start_at,start_at+interval '1 month',900,'USD');
  end if;
  foreach change in array array['{"merchant":"other"}'::jsonb,'{"provider_customer":"other"}',
   '{"currency":"EUR"}','{"signed_contract":"other"}','{"consent_sha256":"bad"}',
   '{"evidence_sha256":"bad"}','{"amount_minor":2001}','{"amount_minor":0}',
   '{"period_end":"2030-01-01"}','{"environment":"sandbox"}'] loop
   begin perform payment_api.import_siren_usage(s||change); assert false;
   exception when raise_exception then assert sqlerrm='invalid usage statement'; end;
  end loop;
  set local role software_usage_importer;
  assert payment_api.import_siren_usage(s)->>'result'='accepted';
  assert payment_api.import_siren_usage(s)->>'result'='replay';
  begin perform payment_api.import_siren_usage(s||'{"amount_minor":100}'); assert false;
  exception when raise_exception then assert sqlerrm='conflicting usage replay'; end;
  reset role;
  pid:=case when s->>'provider'='stripe' then 'cs_live_abc' else 'ORDER' end;
  link:=case when s->>'provider'='stripe' then 'https://checkout.stripe.com/c/pay/cs_live_abc#checkout'
        else 'https://www.paypal.com/checkoutnow?token=ORDER' end;
  begin perform payment_api.siren_usage_save(o,s->>'tenant',s->>'payer',pid,link); assert false;
  exception when raise_exception then assert sqlerrm='usage checkout unavailable'; end;
  assert payment_api.siren_usage_checkout(o,'other',s->>'payer')='{}';
  assert payment_api.siren_usage_checkout(o,s->>'tenant','other')='{}';
  assert (select checkout_expires is null from payment.siren_usage_statements where obligation=o);
  first_try:=payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer');
  assert first_try-'checkout_expires'=s;
  assert first_try=payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer');
  begin perform payment_api.siren_usage_save(o,s->>'tenant',s->>'payer',pid,'https://invalid.example'); assert false;
  exception when raise_exception then assert sqlerrm='invalid usage approval'; end;
  assert payment_api.siren_usage_save(o,s->>'tenant',s->>'payer',pid,link)='{"saved":true}';
  assert payment_api.siren_usage_save(o,s->>'tenant',s->>'payer',pid,link)='{"saved":true}';
  assert payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer')=first_try||
     jsonb_build_object('provider_id',pid,'approval_url',link);
  begin perform payment_api.siren_usage_save(o,s->>'tenant',s->>'payer',pid||'X',replace(link,pid,pid||'X')); assert false;
  exception when raise_exception then assert sqlerrm='usage checkout unavailable'; end;
  channel:=s->>'provider';
  amount:=(s->>'amount_minor')::bigint;
  assert not has_function_privilege('payment_app_rw','payment_api.siren_usage_order(text,text,text)','execute');
  assert not has_function_privilege('payment_app_rw',
    'payment_api.siren_usage_event(text,text,text,text,text,text,text,bigint,text)','execute');
  assert payment_api.siren_usage_order(channel,'group',pid)=s;
  assert payment_api.siren_usage_order(channel,'wrong',pid)='{}';
  update payment.siren_usage_statements set checkout_expires=1 where obligation=o;
  assert payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer')='{}';
  assert payment_api.siren_usage_order(channel,'group',pid)=case when channel='paypal' then '{}'::jsonb else s end;
  update payment.siren_usage_statements set checkout_expires=(first_try->>'checkout_expires')::bigint where obligation=o;
  if channel='paypal' then
   begin
    update payment.siren_usage_consents set revoked_at=now() where obligation=o;
    assert payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer')='{}';
    assert payment_api.siren_usage_order(channel,'group',pid)='{}';
    raise exception 'rollback test revocation';
   exception when raise_exception then assert sqlerrm='rollback test revocation'; end;
  end if;
  set local role software_event_writer;
  assert payment_api.siren_usage_order(channel,'group',pid)=s;
  begin perform payment_api.siren_usage_event(channel,'group','','charge','','r','refunded',amount,'USD'); assert false;
  exception when no_data_found then null; end;
  begin perform payment_api.siren_usage_event(channel,'group',pid,'charge','wrong','p','paid',amount,'USD'); assert false;
  exception when raise_exception then assert sqlerrm='usage receipt mismatch'; end;
  begin perform payment_api.siren_usage_event(channel,'group',pid,'charge','customer','p','paid',amount,'EUR'); assert false;
  exception when raise_exception then assert sqlerrm='usage receipt mismatch'; end;
  assert payment_api.siren_usage_event(channel,'group',pid,'charge','customer','p','paid',amount,'USD')->>'result'='accepted';
  assert payment_api.siren_usage_event(channel,'group',pid,'charge','customer','p','paid',amount,'USD')->>'result'='replay';
  assert payment_api.siren_usage_event(channel,'group',pid,'charge','customer','p2','paid',amount,'USD')->>'result'='replay';
  begin perform payment_api.siren_usage_event(channel,'group',pid,'other','customer','p3','paid',amount,'USD'); assert false;
  exception when raise_exception then assert sqlerrm='usage receipt mismatch'; end;
  begin perform payment_api.siren_usage_event(channel,'group','','charge','','p','refunded',amount,'USD'); assert false;
  exception when raise_exception then assert sqlerrm='conflicting usage event'; end;
  begin perform payment_api.siren_usage_event(channel,'group','','charge','','r','refunded',amount-1,'USD'); assert false;
  exception when raise_exception then assert sqlerrm='usage receipt mismatch'; end;
  reset role;
  assert payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer')='{}';
  -- Refund notifications may arrive long after the checkout has expired.
  update payment.siren_usage_statements set checkout_expires=1 where obligation=o;
  set local role software_event_writer;
  assert payment_api.siren_usage_order(channel,'group',pid)->>'paid_charge'='charge';
  assert payment_api.siren_usage_event(channel,'group','','charge','','r','refunded',amount,'USD')->>'result'='accepted';
  assert payment_api.siren_usage_event(channel,'group',null,'charge',null,'r','refunded',amount,'USD')->>'result'='replay';
  assert payment_api.siren_usage_event(channel,'group',pid,'charge','customer','p','paid',amount,'USD')->>'result'='replay';
  reset role;
  assert payment_api.siren_usage_checkout(o,s->>'tenant',s->>'payer')='{}';
  assert (select refunded_at is not null from payment.siren_usage_statements where obligation=o);
  update payment.siren_usage_consents set revoked_at=now() where obligation=o;
  assert payment_api.siren_usage_order(channel,'group',pid)=s||'{"paid_charge":"charge","order_paid":true}'::jsonb;
 end loop;
 assert (select count(*) from payment.siren_usage_statements)=2;
end $$;
rollback;
