begin;
-- Private sandbox input. Only the trusted contract importer may provision
-- a verified consent, before the dedicated quota starts. No client insert grant.
create table payment.software_usage_terms (
 quota_id uuid primary key references bifurcate_metering.quotas,
 obligation uuid not null unique,
 tenant text not null check (btrim(tenant)<>''),
 actor uuid not null,
 model_id uuid not null references bifurcate_metering.models,
 resource_ref text not null,
 merchant text not null check (btrim(merchant)<>''),
 provider text not null check (provider in ('stripe','paypal')),
 revision text not null check (btrim(revision)<>''),
 consent_sha256 text not null check (consent_sha256 ~ '^[0-9a-f]{64}$'),
 included numeric not null check (included>=0 and included<1e21 and included=trunc(included,9)),
 bundle_minor integer not null check (bundle_minor>0),
 ceiling_minor integer not null check (ceiling_minor between 1 and 99999999),
 approved_at timestamptz not null,
 revoked_at timestamptz,
 period_start timestamptz not null,
 unique(tenant,period_start),
 check (period_start=date_trunc('month',period_start at time zone 'UTC') at time zone 'UTC'),
 check (bundle_minor=1 and ceiling_minor=2000),
 check ((revision='siren-monthly-v1' and included=1000) or (revision='siren-usage-v1' and included=0))
);

create function payment.bind_software_usage_terms() returns trigger language plpgsql
set search_path=pg_catalog as $$
begin
 if tg_op='UPDATE' then
   if old.revoked_at is not null or new.revoked_at is null or
      (to_jsonb(new)-'revoked_at')<>(to_jsonb(old)-'revoked_at') then
     raise exception 'immutable usage terms';
   end if;
   new.revoked_at:=clock_timestamp();
   update payment.software_sandbox_bills set expires_at=least(expires_at,new.revoked_at)
   where id=old.obligation and closeout='bifurcate:'||old.quota_id;
   return new;
 end if;
 new.approved_at:=clock_timestamp();
 if not exists (
   select 1 from bifurcate_metering.quotas q
   join bifurcate_metering.models m on m.id=q.model_id
   join billing.accounts a on a.id=q.consumer_account
   join billing.accounts supplier on supplier.id=m.owner_account
   where supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
   and m.name='siren-observer/observability.v1' and m.revision=new.revision
   and m.meter='catalog.siren.request' and m.measurement_unit='successful request'
   and m.bundle_quantity=1 and q.capacity<=new.included+2000
   and q.starts_at=new.period_start and q.ends_at=((new.period_start at time zone 'UTC')+interval '1 month') at time zone 'UTC'
   and q.id=new.quota_id and q.actor=new.actor and q.model_id=new.model_id
   and a.owner_kind='organization' and a.owner_ref=new.tenant
   and q.resource_ref=new.resource_ref and q.request_key='software-usage:'||new.obligation::text
   and q.starts_at>new.approved_at and q.state='active' and q.consumed=0
   and m.price_atoms=0 and q.budget_atoms=0
   for update of q
 ) then raise exception 'unapproved usage scope'; end if;
 return new;
end $$;
create trigger bind_usage_terms before insert or update on payment.software_usage_terms
for each row execute function payment.bind_software_usage_terms();

create table payment.software_usage_statements (
 quota_id uuid primary key references payment.software_usage_terms,
 quantity numeric(30,9) not null,
 excess numeric(30,9) not null,
 amount_minor integer not null check (amount_minor>=0),
 evidence_sha256 text not null,
 closed_at timestamptz not null default now()
);

-- Called by the sandbox closeout worker, never exposed to payer roles.
create function payment_api.close_software_usage(p_quota uuid) returns jsonb
language plpgsql security invoker set search_path=pg_catalog as $$
declare
 t payment.software_usage_terms;
 q bifurcate_metering.quotas;
 m bifurcate_metering.models;
 s payment.software_usage_statements;
 n numeric;
 fingerprint text;
 overage numeric;
 cents numeric;
begin
 select * into strict t from payment.software_usage_terms where quota_id=p_quota for update;
 if t.revoked_at is not null then raise exception 'revoked usage terms'; end if;
 select * into s from payment.software_usage_statements where quota_id=p_quota;
 if found then return to_jsonb(s); end if;
 select * into strict q from bifurcate_metering.quotas where id=p_quota for update;
 select * into strict m from bifurcate_metering.models where id=q.model_id;
 if q.state<>'closed' or q.ends_at>now() or q.committed_atoms<>0 or q.settled_atoms<>0
    or q.budget_atoms<>0 or m.price_atoms<>0 or t.model_id<>q.model_id
    or t.period_start<>q.starts_at or t.approved_at>=q.starts_at
    or q.ends_at<>((t.period_start at time zone 'UTC')+interval '1 month') at time zone 'UTC'
    or t.resource_ref<>q.resource_ref or t.actor<>q.actor then
   raise exception 'quota cannot be collected';
 end if;
 select coalesce(sum(quantity),0),
   encode(sha256(convert_to(coalesce(string_agg(id::text||':'||quantity::text||':'||evidence_sha256,',' order by id),''),'UTF8')),'hex')
 into n,fingerprint from bifurcate_metering.measurements
 where quota_id=p_quota and state='settled' and charge_atoms=0 and refunded_atoms=0
 and period_start>=q.starts_at and period_end<=q.ends_at;
 if n<>q.consumed or exists(select from bifurcate_metering.measurements where quota_id=p_quota
    and (state<>'settled' or charge_atoms<>0 or refunded_atoms<>0 or period_start<q.starts_at or period_end>q.ends_at or quantity<>trunc(quantity)))
 then raise exception 'usage evidence mismatch'; end if;
 if exists (
   select from bifurcate_metering.measurements own
   join bifurcate_metering.measurements other on other.event_id=own.event_id and other.quota_id<>own.quota_id
   join bifurcate_metering.quotas oq on oq.id=other.quota_id
   join bifurcate_metering.models om on om.id=oq.model_id
   where own.quota_id=p_quota and oq.consumer_account=q.consumer_account and om.meter=m.meter
 ) then raise exception 'repeated source event'; end if;
 overage:=greatest(n-t.included,0);
 -- Prorate across the whole period. Round fractional cents up once.
 cents:=div(overage*t.bundle_minor,m.bundle_quantity)
       + case when mod(overage*t.bundle_minor,m.bundle_quantity)>0 then 1 else 0 end;
 if cents>t.ceiling_minor then
    raise exception 'usage outside collection limits';
 end if;
 insert into payment.software_usage_statements(quota_id,quantity,excess,amount_minor,evidence_sha256)
 values(p_quota,n,overage,cents,fingerprint) returning * into s;
 -- Preserve sub-minimum statements without increasing a customer's price.
 if cents>0 and (t.provider='paypal' or cents>=50) then
  insert into payment.software_sandbox_bills(id,tenant,payer,merchant,revision,provider,mode,amount_minor,period,closeout,expires_at)
  values(t.obligation,t.tenant,'re8ch:user:'||t.actor,t.merchant,t.revision,t.provider,'usage',cents,
    extract(epoch from q.starts_at)::text||'/'||extract(epoch from q.ends_at)::text,
    'bifurcate:'||q.id, now()+interval '1 day');
 end if;
 return to_jsonb(s);
end $$;
revoke all on payment.software_usage_terms,payment.software_usage_statements from public,payment_app_rw,payment_app_ro,payment_pgrst;
revoke all on function payment_api.close_software_usage(uuid), payment.bind_software_usage_terms() from public,payment_app_rw,payment_app_ro,payment_pgrst;
commit;
