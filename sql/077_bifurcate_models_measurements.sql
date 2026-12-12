begin transaction isolation level serializable;
create schema bifurcate_metering;
create table bifurcate_metering.models (
  id uuid primary key default gen_random_uuid(), owner_account uuid not null references billing.accounts(id),
  name text not null check(length(name) between 1 and 120), revision text not null check(length(revision) between 1 and 80),
  meter text not null check(meter ~ '^[a-z][a-z0-9_.-]{0,79}$'), measurement_unit text not null check(length(measurement_unit) between 1 and 80),
  bundle_quantity numeric(30,9) not null check(bundle_quantity>0), price_atoms bigint not null check(price_atoms>=0),
  public boolean not null default false, active boolean not null default true,
  created_at timestamptz not null default now(), unique(owner_account,name,revision)
);
create table bifurcate_metering.quotas (
  id uuid primary key default gen_random_uuid(), model_id uuid not null references bifurcate_metering.models(id),
  consumer_account uuid not null references billing.accounts(id), resource_ref text not null check(length(resource_ref) between 1 and 500),
  capacity numeric(30,9) not null check(capacity>=0), consumed numeric(30,9) not null default 0 check(consumed>=0 and consumed<=capacity),
  starts_at timestamptz not null, ends_at timestamptz not null, allow_provider boolean not null,
  budget_atoms bigint not null check(budget_atoms>=0), committed_atoms bigint not null default 0 check(committed_atoms>=0 and committed_atoms<=budget_atoms),
  settled_atoms bigint not null default 0 check(settled_atoms>=0 and settled_atoms<=committed_atoms),
  released_atoms bigint not null default 0 check(released_atoms>=0),
  escrow_account uuid not null unique references billing.accounts(id), fee_basis_points integer not null check(fee_basis_points between 0 and 10000),
  state text not null default 'active' check(state in ('active','closed')), actor uuid not null,
  request_key text not null, created_at timestamptz not null default now(), unique(actor,request_key), check(ends_at>starts_at),
  check(settled_atoms+released_atoms<=budget_atoms)
);
create table bifurcate_metering.measurements (
  id uuid primary key default gen_random_uuid(), quota_id uuid not null references bifurcate_metering.quotas(id), event_id text not null check(length(event_id) between 1 and 100),
  quantity numeric(30,9) not null check(quantity>0), period_start timestamptz not null, period_end timestamptz not null,
  evidence_sha256 text not null check(evidence_sha256 ~ '^[0-9a-f]{64}$'), recorded_by uuid not null,
  provenance text not null check(provenance in ('consumer-reported','provider-reported')),
  charge_atoms bigint not null check(charge_atoms>=0), provider_atoms bigint not null check(provider_atoms>=0),
  platform_atoms bigint not null check(platform_atoms>=0), refunded_atoms bigint not null default 0 check(refunded_atoms>=0 and refunded_atoms<=charge_atoms),
  refunded_platform_atoms bigint not null default 0 check(refunded_platform_atoms>=0 and refunded_platform_atoms<=platform_atoms),
  state text not null default 'recorded' check(state in ('recorded','settled')), created_at timestamptz not null default now(), settled_at timestamptz,
  unique(quota_id,event_id), check(period_end>period_start), check(provider_atoms+platform_atoms=charge_atoms)
);
create table bifurcate_metering.refunds (
  id uuid primary key default gen_random_uuid(), measurement_id uuid not null references bifurcate_metering.measurements(id),
  request_key text not null, amount_atoms bigint not null check(amount_atoms>0), platform_atoms bigint not null check(platform_atoms>=0),
  provider_transfer uuid, platform_transfer uuid, created_at timestamptz not null default now(), unique(measurement_id,request_key)
);
-- Resource declarations/observations are independent facts. They are not a
-- consumer's permission to bill and may honestly report used > capacity.
create table bifurcate_metering.resource_quota_observations (
  event_id text primary key check(length(event_id) between 1 and 200), tenant_ref text,
  resource_ref text not null check(length(resource_ref) between 1 and 500), meter text not null,
  measurement_unit text not null, capacity numeric(30,9) not null check(capacity>=0), used numeric(30,9) not null check(used>=0),
  observed_at timestamptz not null, evidence_sha256 text not null check(evidence_sha256 ~ '^[0-9a-f]{64}$'),
  source_ref text not null, received_at timestamptz not null default now()
);

create function bifurcate_metering.exact_quantity(p numeric)
returns boolean language sql immutable as $$ select p is not null and p::text not in ('NaN','Infinity','-Infinity') and p>=0 and p<1e21 and p=trunc(p,9) $$;
create function bifurcate_metering.model_owner(p_model uuid,p_actor uuid,p_tenants text[])
returns boolean language sql stable security definer set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
 select coalesce((select billing.can_use(owner_account,p_actor,p_tenants) from bifurcate_metering.models where id=p_model),false)
$$;
create function bifurcate_metering.quota_access(p_quota uuid,p_actor uuid,p_tenants text[],p_provider boolean default true)
returns boolean language sql stable security definer set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
 select coalesce((select billing.can_use(q.consumer_account,p_actor,p_tenants) or
   (p_provider and q.allow_provider and bifurcate_metering.model_owner(q.model_id,p_actor,p_tenants)) from bifurcate_metering.quotas q where q.id=p_quota),false)
$$;

create function payment_api.bifurcate_model_register(p_actor uuid,p_tenants text[],p_owner_account uuid,p_name text,p_revision text,
 p_meter text,p_measurement_unit text,p_bundle_quantity numeric,p_price_atoms bigint,p_public boolean)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare old bifurcate_metering.models;
begin
 if not billing.can_use(p_owner_account,p_actor,p_tenants) then raise exception 'model owner denied' using errcode='42501'; end if;
 if not bifurcate_metering.exact_quantity(p_bundle_quantity) or p_bundle_quantity<=0 then raise exception 'invalid exact bundle quantity' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('model:'||p_owner_account||':'||p_name||':'||p_revision,0));
 select * into old from bifurcate_metering.models where owner_account=p_owner_account and name=p_name and revision=p_revision;
 if found then
   if old.meter<>p_meter or old.measurement_unit<>p_measurement_unit or old.bundle_quantity<>p_bundle_quantity or old.price_atoms<>p_price_atoms or old.public<>p_public then
     raise exception 'model revision is immutable' using errcode='23505'; end if;
   return to_jsonb(old)||jsonb_build_object('credit_unit',(select unit from billing.accounts where id=p_owner_account),'rounding','ceil-per-measurement');
 end if;
 insert into bifurcate_metering.models(owner_account,name,revision,meter,measurement_unit,bundle_quantity,price_atoms,public)
 values(p_owner_account,p_name,p_revision,p_meter,p_measurement_unit,p_bundle_quantity,p_price_atoms,p_public) returning * into old;
 return to_jsonb(old)||jsonb_build_object('credit_unit',(select unit from billing.accounts where id=p_owner_account),'rounding','ceil-per-measurement');
end $$;

create function payment_api.bifurcate_model_read(p_actor uuid,p_tenants text[],p_model uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare model bifurcate_metering.models;
begin
 select * into strict model from bifurcate_metering.models where id=p_model;
 if not model.public and not bifurcate_metering.model_owner(p_model,p_actor,p_tenants) then raise exception 'model access denied' using errcode='42501'; end if;
 return to_jsonb(model)||jsonb_build_object('credit_unit',(select unit from billing.accounts where id=model.owner_account),'rounding','ceil-per-measurement');
end $$;

create function payment_api.bifurcate_quota_create(p_actor uuid,p_tenants text[],p_model uuid,p_wallet uuid,p_resource_ref text,
 p_capacity numeric,p_starts timestamptz,p_ends timestamptz,p_allow_provider boolean,p_budget_atoms bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare model bifurcate_metering.models; q bifurcate_metering.quotas; id uuid:=gen_random_uuid(); escrow uuid; fee integer; v_unit text;
begin
 if not billing.can_use(p_wallet,p_actor,p_tenants) then raise exception 'quota consumer denied' using errcode='42501'; end if;
 if not bifurcate_metering.exact_quantity(p_capacity) or p_key is null or length(p_key) not between 8 and 100 or
    p_starts is null or p_ends is null or p_ends<=p_starts or p_ends<=now() or p_ends>now()+interval '366 days' or
    p_budget_atoms is null or p_budget_atoms<0 then raise exception 'invalid quota' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('quota:'||p_actor||':'||p_key,0));
 select * into q from bifurcate_metering.quotas where actor=p_actor and request_key=p_key;
 if found then
   if q.model_id<>p_model or q.consumer_account<>p_wallet or q.resource_ref<>p_resource_ref or q.capacity<>p_capacity or q.starts_at<>p_starts or
     q.ends_at<>p_ends or q.allow_provider<>p_allow_provider or q.budget_atoms<>p_budget_atoms then raise exception 'quota idempotency conflict' using errcode='23505'; end if;
   return to_jsonb(q);
 end if;
 select * into strict model from bifurcate_metering.models where models.id=p_model;
 if not model.active or (not model.public and not bifurcate_metering.model_owner(p_model,p_actor,p_tenants)) then
   raise exception 'model is unavailable' using errcode='42501'; end if;
 select a.unit into strict v_unit from billing.accounts a where a.id=p_wallet;
 if v_unit<>(select a.unit from billing.accounts a where a.id=model.owner_account) then raise exception 'Credit unit mismatch; use funds-pool exchange first' using errcode='22023'; end if;
 if model.price_atoms>0 and p_budget_atoms=0 then raise exception 'explicit Credit budget required' using errcode='22023'; end if;
 select basis_points into fee from billing.platform_fee_versions where effective_at<=now() order by effective_at desc limit 1;
 if fee is null then raise exception 'platform fee policy unavailable' using errcode='22023'; end if;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('system','quota-escrow:'||id,v_unit) returning accounts.id into escrow;
 insert into bifurcate_metering.quotas(id,model_id,consumer_account,resource_ref,capacity,starts_at,ends_at,allow_provider,budget_atoms,escrow_account,fee_basis_points,actor,request_key)
 values(id,p_model,p_wallet,p_resource_ref,p_capacity,p_starts,p_ends,p_allow_provider,p_budget_atoms,escrow,fee,p_actor,p_key) returning * into q;
 if p_budget_atoms>0 then perform billing.omni_post('reserve','quota:'||q.id||':reserve',p_wallet,escrow,p_budget_atoms); end if;
 return to_jsonb(q);
end $$;

create function payment_api.bifurcate_quota_read(p_actor uuid,p_tenants text[],p_quota uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
begin
 if not bifurcate_metering.quota_access(p_quota,p_actor,p_tenants) then raise exception 'quota access denied' using errcode='42501'; end if;
 return (select to_jsonb(q)||jsonb_build_object('available_quantity',q.capacity-q.consumed,'credit_unit',a.unit,
 'escrow_balance',billing.omni_balance(q.escrow_account)) from bifurcate_metering.quotas q join billing.accounts a on a.id=q.consumer_account where q.id=p_quota);
end $$;

create function payment_api.bifurcate_measurement_record(p_actor uuid,p_tenants text[],p_quota uuid,p_event_id text,p_quantity numeric,
 p_start timestamptz,p_end timestamptz,p_evidence_sha256 text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare q bifurcate_metering.quotas; model bifurcate_metering.models; old bifurcate_metering.measurements; charge bigint; fee bigint; source text;
begin
 select * into strict q from bifurcate_metering.quotas where id=p_quota for update;
 if not bifurcate_metering.quota_access(p_quota,p_actor,p_tenants) then raise exception 'measurement writer denied' using errcode='42501'; end if;
 if not bifurcate_metering.exact_quantity(p_quantity) or p_quantity<=0 or p_event_id is null or length(p_event_id) not between 1 and 100 or
    p_evidence_sha256 is null or p_evidence_sha256 !~ '^[0-9a-f]{64}$' or p_start is null or p_end is null or p_end<=p_start or
    p_start<q.starts_at or p_end>q.ends_at or p_end>now()+interval '5 minutes' then raise exception 'invalid measurement' using errcode='22023'; end if;
 select * into old from bifurcate_metering.measurements where quota_id=p_quota and event_id=p_event_id;
 if found then
   if old.quantity<>p_quantity or old.period_start<>p_start or old.period_end<>p_end or old.evidence_sha256<>p_evidence_sha256 then
     raise exception 'measurement idempotency conflict' using errcode='23505'; end if;
   return to_jsonb(old);
 end if;
 if q.state<>'active' or q.ends_at<=now() then raise exception 'quota closed or expired' using errcode='22023'; end if;
 select * into strict model from bifurcate_metering.models where id=q.model_id;
 if not model.active then raise exception 'model inactive' using errcode='22023'; end if;
 if q.consumed+p_quantity>q.capacity then raise exception 'quota capacity exceeded' using errcode='P0001'; end if;
 charge:=ceil(p_quantity/model.bundle_quantity*model.price_atoms)::bigint;
 if charge>q.budget_atoms-q.committed_atoms then raise exception 'quota Credit budget exceeded' using errcode='P0001'; end if;
 fee:=floor(charge::numeric*q.fee_basis_points/10000)::bigint;
 source:=case when billing.can_use(q.consumer_account,p_actor,p_tenants) then 'consumer-reported' else 'provider-reported' end;
 insert into bifurcate_metering.measurements(quota_id,event_id,quantity,period_start,period_end,evidence_sha256,recorded_by,provenance,charge_atoms,provider_atoms,platform_atoms)
 values(p_quota,p_event_id,p_quantity,p_start,p_end,p_evidence_sha256,p_actor,source,charge,charge-fee,fee) returning * into old;
 update bifurcate_metering.quotas set consumed=consumed+p_quantity,committed_atoms=committed_atoms+charge where id=p_quota;
 return to_jsonb(old);
end $$;

create function payment_api.bifurcate_measurement_settle(p_actor uuid,p_tenants text[],p_measurement uuid)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare m bifurcate_metering.measurements; q bifurcate_metering.quotas; model bifurcate_metering.models; revenue uuid; v_unit text;
begin
 select * into strict m from bifurcate_metering.measurements where id=p_measurement;
 select * into strict q from bifurcate_metering.quotas where id=m.quota_id for update;
 if not bifurcate_metering.quota_access(q.id,p_actor,p_tenants) then raise exception 'settlement actor denied' using errcode='42501'; end if;
 select * into strict m from bifurcate_metering.measurements where id=p_measurement for update;
 if m.state='settled' then return to_jsonb(m); end if;
 select * into strict model from bifurcate_metering.models where id=q.model_id;
 select a.unit into strict v_unit from billing.accounts a where id=q.consumer_account;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('system','revenue',v_unit) on conflict(owner_kind,owner_ref,unit) do nothing;
 select a.id into strict revenue from billing.accounts a where owner_kind='system' and owner_ref='revenue' and a.unit=v_unit;
 if m.provider_atoms>0 then perform billing.omni_post('settle','measurement:'||m.id||':provider',q.escrow_account,model.owner_account,m.provider_atoms); end if;
 if m.platform_atoms>0 then perform billing.omni_post('settle','measurement:'||m.id||':platform',q.escrow_account,revenue,m.platform_atoms); end if;
 update bifurcate_metering.measurements set state='settled',settled_at=now() where id=m.id returning * into m;
 update bifurcate_metering.quotas set settled_atoms=settled_atoms+m.charge_atoms where id=q.id;
 return to_jsonb(m);
end $$;

create function payment_api.bifurcate_measurement_refund(p_actor uuid,p_tenants text[],p_measurement uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare m bifurcate_metering.measurements; q bifurcate_metering.quotas; model bifurcate_metering.models; old bifurcate_metering.refunds; platform_delta bigint; provider_delta bigint; revenue uuid; v_unit text; pt uuid; ft uuid;
begin
 select * into strict m from bifurcate_metering.measurements where id=p_measurement;
 select * into strict q from bifurcate_metering.quotas where id=m.quota_id for update;
 select * into strict model from bifurcate_metering.models where id=q.model_id;
 if not bifurcate_metering.model_owner(model.id,p_actor,p_tenants) then raise exception 'only model provider may authorize a service refund' using errcode='42501'; end if;
 select * into strict m from bifurcate_metering.measurements where id=p_measurement for update;
 if p_amount is null or p_amount<=0 or p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid refund' using errcode='22023'; end if;
 select * into old from bifurcate_metering.refunds where measurement_id=p_measurement and request_key=p_key;
 if found then
   if old.amount_atoms<>p_amount then raise exception 'refund idempotency conflict' using errcode='23505'; end if;
   return to_jsonb(old);
 end if;
 if m.state<>'settled' or p_amount>m.charge_atoms-m.refunded_atoms then raise exception 'refund exceeds settled charge' using errcode='22023'; end if;
 platform_delta:=floor((m.refunded_atoms::numeric+p_amount)*m.platform_atoms/m.charge_atoms)::bigint-m.refunded_platform_atoms;
 provider_delta:=p_amount-platform_delta;
 select a.unit into strict v_unit from billing.accounts a where id=q.consumer_account;
 select a.id into strict revenue from billing.accounts a where owner_kind='system' and owner_ref='revenue' and a.unit=v_unit;
 if provider_delta>0 then pt:=billing.omni_post('refund','measurement-refund:'||m.id||':'||p_key||':provider',model.owner_account,q.consumer_account,provider_delta); end if;
 if platform_delta>0 then ft:=billing.omni_post('refund','measurement-refund:'||m.id||':'||p_key||':platform',revenue,q.consumer_account,platform_delta); end if;
 insert into bifurcate_metering.refunds(measurement_id,request_key,amount_atoms,platform_atoms,provider_transfer,platform_transfer)
 values(m.id,p_key,p_amount,platform_delta,pt,ft) returning * into old;
 update bifurcate_metering.measurements set refunded_atoms=refunded_atoms+p_amount,refunded_platform_atoms=refunded_platform_atoms+platform_delta where id=m.id;
 -- A financial refund never erases physical consumption or restores quota.
 return to_jsonb(old);
end $$;

create function payment_api.bifurcate_quota_close(p_actor uuid,p_tenants text[],p_quota uuid)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare q bifurcate_metering.quotas; remaining bigint;
begin
 select * into strict q from bifurcate_metering.quotas where id=p_quota for update;
 if not billing.can_use(q.consumer_account,p_actor,p_tenants) then raise exception 'quota consumer denied' using errcode='42501'; end if;
 if q.state='closed' then return to_jsonb(q); end if;
 if exists(select 1 from bifurcate_metering.measurements where quota_id=q.id and state<>'settled') then raise exception 'settle recorded measurements before closing' using errcode='P0001'; end if;
 remaining:=q.budget_atoms-q.settled_atoms;
 if remaining>0 then perform billing.omni_post('release','quota:'||q.id||':release',q.escrow_account,q.consumer_account,remaining); end if;
 update bifurcate_metering.quotas set state='closed',released_atoms=remaining where id=q.id returning * into q;
 return to_jsonb(q);
end $$;

create function payment_api.bifurcate_quota_reconcile(p_actor uuid,p_tenants text[],p_quota uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare q bifurcate_metering.quotas; actual bigint; expected bigint; used numeric; committed numeric; settled numeric;
begin
 if not bifurcate_metering.quota_access(p_quota,p_actor,p_tenants) then raise exception 'quota access denied' using errcode='42501'; end if;
 select * into strict q from bifurcate_metering.quotas where id=p_quota;
 actual:=billing.omni_balance(q.escrow_account); expected:=q.budget_atoms-q.settled_atoms-q.released_atoms;
 select coalesce(sum(quantity),0),coalesce(sum(charge_atoms),0),coalesce(sum(charge_atoms) filter(where state='settled'),0)
 into used,committed,settled from bifurcate_metering.measurements where quota_id=q.id;
 return jsonb_build_object('quota_id',q.id,'ledger_escrow_atoms',actual,'expected_escrow_atoms',expected,'escrow_difference',actual-expected,
  'quantity_difference',q.consumed-used,'committed_difference',q.committed_atoms-committed,'settled_difference',q.settled_atoms-settled,
  'balanced',actual=expected and q.consumed=used and q.committed_atoms=committed and q.settled_atoms=settled);
end $$;

create function payment_api.bifurcate_resource_observe(p_event_id text,p_tenant text,p_resource text,p_meter text,p_unit text,p_capacity numeric,p_used numeric,p_observed timestamptz,p_evidence text,p_source text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,pg_catalog,pg_temp as $$
declare old bifurcate_metering.resource_quota_observations;
begin
 if not bifurcate_metering.exact_quantity(p_capacity) or not bifurcate_metering.exact_quantity(p_used) or p_observed is null or p_observed>now()+interval '5 minutes' or
 p_event_id is null or p_evidence is null or p_evidence !~ '^[0-9a-f]{64}$' or nullif(p_source,'') is null then raise exception 'invalid resource quota observation' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('quota-observation:'||p_event_id,0));
 select * into old from bifurcate_metering.resource_quota_observations where event_id=p_event_id;
 if found then
 if old.tenant_ref is distinct from p_tenant or old.resource_ref<>p_resource or old.meter<>p_meter or old.measurement_unit<>p_unit or old.capacity<>p_capacity or old.used<>p_used or old.observed_at<>p_observed or old.evidence_sha256<>p_evidence or old.source_ref<>p_source then raise exception 'observation idempotency conflict' using errcode='23505'; end if;
 return to_jsonb(old)||jsonb_build_object('provenance','platform-observed','over_capacity',p_used>p_capacity,'accounting_posted',false);
 end if;
 insert into bifurcate_metering.resource_quota_observations(event_id,tenant_ref,resource_ref,meter,measurement_unit,capacity,used,observed_at,evidence_sha256,source_ref)
 values(p_event_id,p_tenant,p_resource,p_meter,p_unit,p_capacity,p_used,p_observed,p_evidence,p_source) returning * into old;
 return to_jsonb(old)||jsonb_build_object('provenance','platform-observed','over_capacity',p_used>p_capacity,'accounting_posted',false);
end $$;

create function payment_api.bifurcate_resource_quotas(p_tenants text[])
returns jsonb language sql stable security definer set search_path=bifurcate_metering,pg_catalog,pg_temp as $$
 select jsonb_build_object('items',coalesce(jsonb_agg(to_jsonb(s)),'[]'::jsonb)) from
 (select distinct on(tenant_ref,resource_ref,meter) * from bifurcate_metering.resource_quota_observations
 where tenant_ref=any(coalesce(p_tenants,array[]::text[])) order by tenant_ref,resource_ref,meter,observed_at desc,event_id desc) s
$$;
revoke all on schema bifurcate_metering from public;
-- Business RPC definers own their private objects, without database superuser authority.
do $$ declare object record; begin
 for object in select c.oid::regclass identity from pg_class c join pg_namespace n on n.oid=c.relnamespace
   where n.nspname='bifurcate_metering' and c.relkind='r' loop
   execute format('alter table %s owner to re8ch_billing_owner',object.identity);
 end loop;
 for object in select p.oid::regprocedure identity from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where (n.nspname='bifurcate_metering') or (n.nspname='payment_api' and p.proname~'^bifurcate_') loop
   execute format('alter function %s owner to re8ch_billing_owner',object.identity);
 end loop;
end $$;
grant usage on schema bifurcate_metering,omni_ledger to re8ch_billing_owner;
grant select on omni_ledger.account_balances to re8ch_billing_owner;
grant select,insert on omni_ledger.ledgers,omni_ledger.accounts,omni_ledger.transfers to re8ch_billing_owner;

revoke all on all tables in schema bifurcate_metering from public;
revoke all on all functions in schema bifurcate_metering from public;
revoke all on all functions in schema payment_api from public;
grant execute on function payment_api.bifurcate_model_register(uuid,text[],uuid,text,text,text,text,numeric,bigint,boolean),
 payment_api.bifurcate_quota_create(uuid,text[],uuid,uuid,text,numeric,timestamptz,timestamptz,boolean,bigint,text),
 payment_api.bifurcate_measurement_record(uuid,text[],uuid,text,numeric,timestamptz,timestamptz,text),
 payment_api.bifurcate_measurement_settle(uuid,text[],uuid),payment_api.bifurcate_measurement_refund(uuid,text[],uuid,bigint,text),
 payment_api.bifurcate_quota_close(uuid,text[],uuid),payment_api.bifurcate_resource_observe(text,text,text,text,text,numeric,numeric,timestamptz,text,text) to payment_app_rw;
grant execute on function payment_api.bifurcate_model_read(uuid,text[],uuid),payment_api.bifurcate_quota_read(uuid,text[],uuid),
 payment_api.bifurcate_quota_reconcile(uuid,text[],uuid),payment_api.bifurcate_resource_quotas(text[]) to payment_app_ro;
notify pgrst,'reload schema';
commit;
