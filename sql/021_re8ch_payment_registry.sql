begin;

create extension if not exists pgcrypto with schema public;
create schema if not exists payment;
create schema if not exists payment_api;

do $$
begin
  if not exists (select 1 from pg_roles where rolname='payment_app_ro') then create role payment_app_ro nologin; end if;
  if not exists (select 1 from pg_roles where rolname='payment_app_rw') then create role payment_app_rw nologin; end if;
  if not exists (select 1 from pg_roles where rolname='payment_pgrst') then create role payment_pgrst nologin noinherit; end if;
  if not exists (select 1 from pg_roles where rolname='payment_migrator') then create role payment_migrator nologin; end if;
end $$;

grant payment_app_ro to payment_app_rw;
alter role payment_pgrst inherit;
grant payment_app_ro, payment_app_rw to payment_pgrst with inherit true;
grant usage on schema payment, payment_api to payment_app_ro, payment_app_rw, payment_pgrst;

do $$ begin
  create type payment.payment_status as enum ('requires_action','processing','succeeded','failed','cancelled');
exception when duplicate_object then null; end $$;
do $$ begin
  create type payment.refund_status as enum ('requested','processing','succeeded','failed','cancelled');
exception when duplicate_object then null; end $$;

create table if not exists payment.payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null,
  business_reference text not null,
  payer_subject text not null,
  amount_minor bigint not null check (amount_minor > 0),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  status payment.payment_status not null default 'requires_action',
  idempotency_key text not null,
  expires_at timestamptz,
  version bigint not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, idempotency_key),
  unique (tenant_id, business_reference)
);

create table if not exists payment.payment_attempts (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references payment.payments(id) on delete restrict,
  attempt_no integer not null check (attempt_no > 0),
  orchestrator text not null default 'hyperswitch',
  connector text not null,
  payment_scene text not null,
  merchant_scope text not null,
  orchestrator_id text,
  provider_trade_no text,
  status payment.payment_status not null default 'requires_action',
  provider_updated_at timestamptz,
  error_code text,
  client_action jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(payment_id, attempt_no),
  unique(orchestrator, orchestrator_id),
  unique(connector, merchant_scope, provider_trade_no)
);
alter table payment.payment_attempts add column if not exists client_action jsonb not null default '{}'::jsonb;

create table if not exists payment.payment_events (
  sequence_no bigint generated always as identity primary key,
  event_id uuid not null unique default gen_random_uuid(),
  payment_id uuid not null references payment.payments(id) on delete restrict,
  attempt_id uuid references payment.payment_attempts(id) on delete restrict,
  source text not null,
  merchant_scope text not null,
  source_event_id text,
  event_type text not null,
  occurred_at timestamptz,
  received_at timestamptz not null default now(),
  normalized_payload jsonb not null default '{}'::jsonb,
  raw_payload_hash bytea not null,
  raw_payload_ref text,
  previous_event_hash bytea,
  event_hash bytea not null,
  signature_verified boolean not null,
  unique(source, merchant_scope, source_event_id)
);

create table if not exists payment.refunds (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references payment.payments(id) on delete restrict,
  amount_minor bigint not null check (amount_minor > 0),
  status payment.refund_status not null default 'requested',
  idempotency_key text not null,
  orchestrator_ref text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(payment_id, idempotency_key)
);

create table if not exists payment.outbox_events (
  id bigint generated always as identity primary key,
  event_id uuid not null unique default gen_random_uuid(),
  tenant_id text not null,
  payment_id uuid not null references payment.payments(id) on delete restrict,
  business_reference text not null,
  event_type text not null,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  delivered_at timestamptz,
  attempts integer not null default 0
);

create table if not exists payment.audit_batches (
  id bigint generated always as identity primary key,
  first_sequence bigint not null,
  last_sequence bigint not null,
  merkle_root bytea not null,
  previous_batch_root bytea,
  signing_key_id text,
  signature bytea,
  anchor_receipt jsonb,
  created_at timestamptz not null default now(),
  unique(first_sequence, last_sequence),
  check(first_sequence <= last_sequence)
);

create index if not exists payment_payments_payer_created_idx on payment.payments(tenant_id, payer_subject, created_at desc);
create index if not exists payment_payments_status_updated_idx on payment.payments(status, updated_at);
create index if not exists payment_attempts_payment_idx on payment.payment_attempts(payment_id, attempt_no desc);
create index if not exists payment_events_payment_idx on payment.payment_events(payment_id, sequence_no);
create index if not exists payment_outbox_pending_idx on payment.outbox_events(id) where delivered_at is null;

create or replace function payment.append_event(
  p_payment_id uuid,
  p_attempt_id uuid,
  p_source text,
  p_merchant_scope text,
  p_source_event_id text,
  p_event_type text,
  p_occurred_at timestamptz,
  p_normalized_payload jsonb,
  p_raw_payload_hash_hex text,
  p_raw_payload_ref text,
  p_signature_verified boolean
) returns payment.payment_events
language plpgsql security definer
set search_path=payment,public,pg_temp
as $$
declare
  v_previous bytea;
  v_row payment.payment_events;
  v_event_id uuid := gen_random_uuid();
  v_raw_hash bytea := decode(p_raw_payload_hash_hex, 'hex');
begin
  perform pg_advisory_xact_lock(hashtextextended('re8ch-payment-event-chain', 0));
  if p_source_event_id is not null then
    select * into v_row from payment.payment_events
     where source=p_source and merchant_scope=p_merchant_scope and source_event_id=p_source_event_id;
    if found then return v_row; end if;
  end if;
  select event_hash into v_previous from payment.payment_events order by sequence_no desc limit 1;
  insert into payment.payment_events(
    event_id,payment_id,attempt_id,source,merchant_scope,source_event_id,event_type,
    occurred_at,normalized_payload,raw_payload_hash,raw_payload_ref,previous_event_hash,event_hash,signature_verified
  ) values (
    v_event_id,p_payment_id,p_attempt_id,p_source,p_merchant_scope,p_source_event_id,p_event_type,
    p_occurred_at,coalesce(p_normalized_payload,'{}'::jsonb),v_raw_hash,p_raw_payload_ref,v_previous,
    digest('re8ch.payment.event.v1|'||v_event_id::text||'|'||p_payment_id::text||'|'||p_source||'|'||p_event_type||'|'||coalesce(p_normalized_payload,'{}'::jsonb)::text||'|'||encode(coalesce(v_previous,''::bytea),'hex'),'sha256'),
    p_signature_verified
  ) returning * into v_row;
  return v_row;
end $$;

create or replace function payment_api.payment_create(
  p_tenant_id text,
  p_payer_subject text,
  p_business_reference text,
  p_amount_minor bigint,
  p_currency text,
  p_idempotency_key text,
  p_connector text,
  p_payment_scene text,
  p_merchant_scope text,
  p_expires_at timestamptz default now()+interval '15 minutes'
) returns jsonb
language plpgsql security definer
set search_path=payment,payment_api,public,pg_temp
as $$
declare v_payment payment.payments; v_attempt payment.payment_attempts;
begin
  if nullif(trim(p_tenant_id),'') is null or nullif(trim(p_payer_subject),'') is null then raise exception 'missing identity'; end if;
  if nullif(trim(p_idempotency_key),'') is null or length(p_idempotency_key)>128 then raise exception 'invalid idempotency key'; end if;
  if p_amount_minor is null or p_amount_minor<=0 then raise exception 'invalid amount'; end if;
  insert into payment.payments(tenant_id,business_reference,payer_subject,amount_minor,currency,idempotency_key,expires_at)
  values(trim(p_tenant_id),trim(p_business_reference),trim(p_payer_subject),p_amount_minor,upper(trim(p_currency)),trim(p_idempotency_key),p_expires_at)
  on conflict(tenant_id,idempotency_key) do nothing;
  select * into v_payment from payment.payments where tenant_id=trim(p_tenant_id) and idempotency_key=trim(p_idempotency_key) for update;
  if v_payment.payer_subject<>trim(p_payer_subject) or v_payment.amount_minor<>p_amount_minor or v_payment.currency<>upper(trim(p_currency)) or v_payment.business_reference<>trim(p_business_reference) then
    raise exception 'idempotency conflict';
  end if;
  insert into payment.payment_attempts(payment_id,attempt_no,connector,payment_scene,merchant_scope)
  values(v_payment.id,1,trim(p_connector),trim(p_payment_scene),trim(p_merchant_scope))
  on conflict(payment_id,attempt_no) do nothing;
  select * into v_attempt from payment.payment_attempts where payment_id=v_payment.id and attempt_no=1;
  if not exists(select 1 from payment.payment_events where payment_id=v_payment.id and event_type='payment.created') then
    perform payment.append_event(v_payment.id,v_attempt.id,'re8ch',trim(p_merchant_scope),v_payment.id::text,'payment.created',now(),jsonb_build_object('amount_minor',v_payment.amount_minor,'currency',v_payment.currency,'connector',v_attempt.connector),encode(digest(v_payment.id::text,'sha256'),'hex'),null,true);
  end if;
  return jsonb_build_object('payment',to_jsonb(v_payment),'attempt',to_jsonb(v_attempt));
end $$;

create or replace function payment_api.payment_bind_orchestrator(
  p_payment_id uuid,p_orchestrator_id text,p_status text,p_client_action jsonb,p_raw_hash_hex text
) returns jsonb language plpgsql security definer
set search_path=payment,payment_api,public,pg_temp as $$
declare v_payment payment.payments; v_attempt payment.payment_attempts;
begin
  select * into v_payment from payment.payments where id=p_payment_id for update;
  if not found then raise exception 'payment not found'; end if;
  update payment.payment_attempts set orchestrator_id=nullif(trim(p_orchestrator_id),''),status=p_status::payment.payment_status,client_action=coalesce(p_client_action,'{}'::jsonb),updated_at=now()
   where payment_id=p_payment_id and attempt_no=1 returning * into v_attempt;
  update payment.payments set status=p_status::payment.payment_status,version=version+1,updated_at=now() where id=p_payment_id returning * into v_payment;
  perform payment.append_event(v_payment.id,v_attempt.id,'hyperswitch',v_attempt.merchant_scope,'bind:'||p_orchestrator_id,'payment.'||p_status,now(),jsonb_build_object('orchestrator_id',p_orchestrator_id,'client_action',coalesce(p_client_action,'{}'::jsonb)),p_raw_hash_hex,null,true);
  return jsonb_build_object('payment',to_jsonb(v_payment),'attempt',to_jsonb(v_attempt));
end $$;

create or replace function payment_api.payment_get(p_payment_id uuid,p_tenant_id text,p_payer_subject text)
returns jsonb language sql stable security definer set search_path=payment,public,pg_temp as $$
  select jsonb_build_object('payment',to_jsonb(p),'attempts',coalesce((select jsonb_agg(to_jsonb(a) order by attempt_no) from payment.payment_attempts a where a.payment_id=p.id),'[]'::jsonb))
  from payment.payments p where p.id=p_payment_id and p.tenant_id=p_tenant_id and p.payer_subject=p_payer_subject;
$$;

create or replace function payment_api.payment_apply_webhook(
  p_orchestrator_id text,
  p_source_event_id text,
  p_status text,
  p_event_type text,
  p_occurred_at timestamptz,
  p_normalized_payload jsonb,
  p_raw_hash_hex text,
  p_signature_verified boolean
) returns jsonb language plpgsql security definer
set search_path=payment,payment_api,public,pg_temp as $$
declare v_payment payment.payments; v_attempt payment.payment_attempts; v_new payment.payment_status; v_event payment.payment_events;
begin
  if not p_signature_verified then raise exception 'unverified webhook'; end if;
  select a.* into v_attempt from payment.payment_attempts a
   where a.orchestrator='hyperswitch' and a.orchestrator_id=p_orchestrator_id for update;
  if not found then raise exception 'payment not found'; end if;
  select p.* into v_payment from payment.payments p where p.id=v_attempt.payment_id for update;
  v_new := case lower(p_status)
    when 'succeeded' then 'succeeded'::payment.payment_status
    when 'failed' then 'failed'::payment.payment_status
    when 'cancelled' then 'cancelled'::payment.payment_status
    when 'processing' then 'processing'::payment.payment_status
    when 'requires_action' then 'requires_action'::payment.payment_status
    else v_payment.status end;
  v_event := payment.append_event(v_payment.id,v_attempt.id,'hyperswitch',v_attempt.merchant_scope,p_source_event_id,p_event_type,p_occurred_at,p_normalized_payload,p_raw_hash_hex,null,true);
  if v_payment.status='succeeded' and v_new<>'succeeded' then v_new:=v_payment.status; end if;
  if v_payment.status<>v_new then
    update payment.payments set status=v_new,version=version+1,updated_at=now() where id=v_payment.id returning * into v_payment;
    update payment.payment_attempts set status=v_new,provider_updated_at=coalesce(p_occurred_at,now()),updated_at=now() where id=v_attempt.id returning * into v_attempt;
    insert into payment.outbox_events(tenant_id,payment_id,business_reference,event_type,payload)
    values(v_payment.tenant_id,v_payment.id,v_payment.business_reference,'payment.'||v_new::text,jsonb_build_object('payment_id',v_payment.id,'business_reference',v_payment.business_reference,'status',v_new,'amount_minor',v_payment.amount_minor,'currency',v_payment.currency));
  end if;
  return jsonb_build_object('payment',to_jsonb(v_payment),'attempt',to_jsonb(v_attempt),'event_sequence',v_event.sequence_no);
end $$;

create or replace function payment_api.payment_list(p_tenant_id text,p_payer_subject text,p_limit integer default 50)
returns jsonb language sql stable security definer set search_path=payment,public,pg_temp as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb)
  from (select * from payment.payments where tenant_id=p_tenant_id and payer_subject=p_payer_subject order by created_at desc limit least(greatest(coalesce(p_limit,50),1),100)) x;
$$;

revoke all on all tables in schema payment from public;
revoke all on all functions in schema payment from public;
revoke all on all functions in schema payment_api from public;
grant select on payment.payments,payment.payment_attempts,payment.payment_events,payment.refunds,payment.audit_batches to payment_app_ro;
grant select,insert,update on payment.payments,payment.payment_attempts,payment.payment_events,payment.refunds,payment.outbox_events,payment.audit_batches to payment_app_rw;
grant usage,select on all sequences in schema payment to payment_app_rw;
grant execute on function payment_api.payment_create(text,text,text,bigint,text,text,text,text,text,timestamptz) to payment_app_rw;
grant execute on function payment_api.payment_bind_orchestrator(uuid,text,text,jsonb,text) to payment_app_rw;
grant execute on function payment_api.payment_get(uuid,text,text) to payment_app_ro;
grant execute on function payment_api.payment_list(text,text,integer) to payment_app_ro;

notify pgrst,'reload schema';
commit;
