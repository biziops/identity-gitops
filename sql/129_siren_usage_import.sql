begin;
-- Independent contract verification in the payment database. The approval
-- role cannot import statements, set approval timestamps or alter terms.
create role software_usage_importer nologin;
create table payment.siren_usage_consents (
 obligation uuid primary key,
 quota_id uuid not null unique,
 tenant text not null check(btrim(tenant)<>''),
 payer text not null check(payer ~ '^re8ch:user:[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'),
 provider text not null check(provider in ('stripe','paypal')),
 merchant text not null check(btrim(merchant)<>''),
 provider_customer text not null check(btrim(provider_customer)<>''),
 signed_contract text not null check(btrim(signed_contract)<>''),
 consent_sha256 text not null check(consent_sha256 ~ '^[0-9a-f]{64}$'),
 revision text not null check(revision in ('siren-monthly-v1','siren-usage-v1')),
 period_start timestamptz not null check(isfinite(period_start) and period_start=date_trunc('month',period_start,'UTC')),
 approved_at timestamptz not null default clock_timestamp() check(approved_at<period_start),
 revoked_at timestamptz,
 unique(tenant,period_start),
 unique(signed_contract,period_start)
);
create table payment.siren_usage_statements (
 obligation uuid primary key references payment.siren_usage_consents,
 payload jsonb not null,
 imported_at timestamptz not null default clock_timestamp(),
 checkout_expires bigint,
 provider_id text unique,
 approval_url text,
 check((provider_id is null)=(approval_url is null)),
 check(provider_id is null or checkout_expires is not null)
);
revoke all on payment.siren_usage_consents,payment.siren_usage_statements
 from public,payment_pgrst,payment_app_rw,payment_app_ro,software_event_writer,software_contract_approver,software_usage_importer;
grant insert(obligation,quota_id,tenant,payer,provider,merchant,provider_customer,signed_contract,
 consent_sha256,revision,period_start) on payment.siren_usage_consents to software_contract_approver;

-- A subscription invoice need not start at UTC month boundaries. Match
-- the actual paid subscription overlapping this usage window.
create view payment.eligible_siren_usage as
 select c.* from payment.siren_usage_consents c
 where c.revoked_at is null and (c.revision='siren-usage-v1' or exists(
   select from payment.software_contract_approvals a
   join payment.software_access_bindings b using(provider,merchant,subscription)
   join payment.software_access_events e using(provider,merchant,subscription)
   where (a.signed_contract,a.evidence_sha256,a.provider,a.merchant,a.customer,a.tenant,a.payer)=
         (c.signed_contract,c.consent_sha256,c.provider,c.merchant,c.provider_customer,c.tenant,c.payer)
     and a.revoked_at is null and b.plan=c.revision and b.service='siren-observer/observability.v1'
     and b.amount_minor=900 and b.period_months=1
     and e.kind='paid' and e.ends>c.period_start
     and e.starts<((c.period_start at time zone 'UTC')+interval '1 month') at time zone 'UTC'
     and not exists(select from payment.software_access_events r
       where (r.provider,r.merchant,r.subscription)=(e.provider,e.merchant,e.subscription)
         and ((r.kind='cancelled' and r.ends<=greatest(e.starts,c.period_start))
           or (r.kind='refunded' and r.charge=e.charge)))
 ));
revoke all on payment.eligible_siren_usage
 from public,payment_pgrst,payment_app_rw,payment_app_ro,software_event_writer,software_contract_approver,software_usage_importer;

-- Only a private worker reading export_siren_usage directly can attest the
-- evidence digest and amount. A digest alone is not proof of provenance.
create function payment_api.import_siren_usage(p_statement jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog set timezone='UTC' as $$
declare
 c payment.siren_usage_consents;
 saved jsonb;
 amount integer;
 result text:='accepted';
begin
 select * into strict c from payment.eligible_siren_usage
 where obligation=(p_statement->>'obligation')::uuid for update;
 amount:=(p_statement->>'amount_minor')::integer;
 if c.period_start+interval '1 month'>statement_timestamp()
   or amount not between (case when c.provider='stripe' then 50 else 1 end) and 2000
   or (p_statement->>'evidence_sha256' ~ '^[a-f0-9]{64}$') is not true
   or p_statement is distinct from (to_jsonb(c)-'approved_at'-'revoked_at')||
       jsonb_build_object('period_end',c.period_start+interval '1 month','amount_minor',amount,
         'currency','USD','evidence_sha256',p_statement->>'evidence_sha256')
   or amount is null then
   raise exception 'invalid usage statement';
 end if;
 insert into payment.siren_usage_statements(obligation,payload) values(c.obligation,p_statement)
 on conflict(obligation) do nothing;
 if not found then
   select payload into strict saved from payment.siren_usage_statements where obligation=c.obligation;
   if saved<>p_statement then raise exception 'conflicting usage replay'; end if;
   result:='replay';
 end if;
 return jsonb_build_object('result',result,'obligation',c.obligation);
end $$;
revoke all on function payment_api.import_siren_usage(jsonb)
 from public,payment_pgrst,payment_app_rw,payment_app_ro,software_event_writer,software_contract_approver;
grant usage on schema payment_api to software_usage_importer;
grant execute on function payment_api.import_siren_usage(jsonb) to software_usage_importer;

create function payment_api.siren_usage_checkout(p_obligation uuid,p_tenant text,p_payer text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare s payment.siren_usage_statements;
begin
 -- Recheck the consent at reservation, then freeze the provider deadline.
 perform 1 from payment.eligible_siren_usage where obligation=p_obligation
   and tenant=p_tenant and payer=p_payer for share;
 if not found then return '{}'::jsonb; end if;
 update payment.siren_usage_statements set checkout_expires=coalesce(checkout_expires,
     floor(extract(epoch from clock_timestamp()+interval '4 hours'))::bigint)
 where obligation=p_obligation and (checkout_expires is null or checkout_expires>extract(epoch from clock_timestamp()))
 returning * into s;
 if not found then return '{}'::jsonb; end if;
 return s.payload||jsonb_strip_nulls(jsonb_build_object('checkout_expires',s.checkout_expires,
   'provider_id',s.provider_id,'approval_url',s.approval_url));
end $$;

create function payment_api.siren_usage_save(p_obligation uuid,p_tenant text,p_payer text,
 p_provider_id text,p_approval_url text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare channel text;
begin
 select provider into strict channel from payment.eligible_siren_usage where obligation=p_obligation
   and tenant=p_tenant and payer=p_payer for share;
 if p_provider_id is null or p_approval_url is null or p_approval_url ~ '[[:space:][:cntrl:]]'
    or (channel='stripe' and (p_provider_id !~ '^cs_live_[A-Za-z0-9]+$'
      or split_part(split_part(p_approval_url,'#',1),'?',1)<>'https://checkout.stripe.com/c/pay/'||p_provider_id))
    or (channel='paypal' and (p_provider_id !~ '^[A-Z0-9]+$'
      or p_approval_url<>'https://www.paypal.com/checkoutnow?token='||p_provider_id))
 then raise exception 'invalid usage approval'; end if;
 update payment.siren_usage_statements set provider_id=p_provider_id,approval_url=p_approval_url
 where obligation=p_obligation and checkout_expires>extract(epoch from clock_timestamp())
   and (provider_id is null or (provider_id,approval_url)=(p_provider_id,p_approval_url));
 if not found then raise exception 'usage checkout unavailable'; end if;
 return '{"saved":true}'::jsonb;
end $$;
revoke all on function payment_api.siren_usage_checkout(uuid,text,text),
 payment_api.siren_usage_save(uuid,text,text,text,text) from public,payment_pgrst,payment_app_ro;
grant execute on function payment_api.siren_usage_checkout(uuid,text,text),
 payment_api.siren_usage_save(uuid,text,text,text,text) to payment_app_rw;
notify pgrst,'reload schema';
commit;
