-- One historical, non-monetary closure. Never enqueue a sale to the same wallet.
\set ON_ERROR_STOP on
begin isolation level serializable;

set local search_path=pg_catalog,pg_temp;
set local statement_timeout='20s';
set local lock_timeout='2s';
do $$begin
 if current_database()<>'re8ch_billing' or pg_is_in_recovery() then raise exception 'wrong primary'; end if;
end$$;

do $$begin
 if exists(select from payment.product_debits d join billing.usage_events e using(event_id)
           where e.service_ref='platform/application.ledger.v1' and e.settled_at is null)
 then raise exception 'existing product debit'; end if;
end$$;
set local role re8ch_billing_owner;
create table billing.ledger_self_use_receipts (
 event_id text primary key references billing.usage_events(event_id),
 account_id uuid not null references billing.accounts(id),
 owner_ref text not null check(owner_ref='admin'),
 price_version_id uuid not null references billing.price_versions(id),
 runtime_seconds bigint not null check(runtime_seconds>0),
 evidence_sha256 text not null check(evidence_sha256 ~ '^[0-9a-f]{64}$'),
 charged_atoms bigint not null check(charged_atoms=0),
 closed_at timestamptz not null
);
revoke all on billing.ledger_self_use_receipts from public,anon,authenticated,service_role,payment_app_ro,payment_app_rw,dbrole_readonly,dbrole_offline,dbrole_admin;
alter table billing.ledger_self_use_receipts enable row level security;

do $close$
declare n integer;
begin
 insert into billing.ledger_self_use_receipts
 select e.event_id,a.id,a.owner_ref,p.id,e.quantity::bigint,e.evidence_sha256,0,now()
 from billing.usage_events e
 join billing.services s using(service_ref)
 join billing.accounts a on a.id=e.account_id and a.owner_kind='organization'
   and a.owner_ref=s.owner_tenant_ref and a.unit='CREDITS'
 join lateral (select * from billing.price_versions v where v.service_ref=e.service_ref
   and v.effective_at<=e.period_start order by v.effective_at desc limit 1) p on true
 join billing.price_components c on c.price_version_id=p.id and c.meter_code=e.meter_code
 where e.service_ref='platform/application.ledger.v1' and a.owner_ref='admin'
   and e.period_start>='2026-11-09 00:00Z' and e.period_end<'2026-11-19 00:00Z'
   and s.updated_at<=e.period_start and s.service_kind='platform'
   and p.source_ref='catalog:ledger:v1' and c.bundle_quantity=3600
   and e.source_kind='platform_gateway' and e.meter_code='instance_runtime'
   and e.quantity=trunc(e.quantity) and e.quantity=extract(epoch from e.period_end-e.period_start)
   and e.received_at>=e.period_end and e.settled_at is null
   and e.settlement_attempted_at is null and e.settlement_error is null
   and not exists(select from billing.usage_charges where event_id=e.event_id)
   and not exists(select from billing.usage_ratings where event_id=e.event_id)
   and not exists(select from billing.revenue_allocations where source_ref='usage:'||e.event_id)
   and not exists(select from billing.gnc_transfer_refs where source_ref in
      ('usage:'||e.event_id||':provider','usage:'||e.event_id||':platform'))
 for update of e;
 get diagnostics n=row_count;
 if n<>10392 or (select sum(runtime_seconds) from billing.ledger_self_use_receipts)<>743817
    or (select count(distinct evidence_sha256) from billing.ledger_self_use_receipts)<>n
    or exists(select from (select period_start,lag(period_end) over(order by period_start) prev
        from billing.usage_events join billing.ledger_self_use_receipts using(event_id)) x where period_start<prev)
 then raise exception 'unexpected self-use cohort'; end if;
 update billing.usage_events e set settled_at=r.closed_at,settlement_attempted_at=r.closed_at
 from billing.ledger_self_use_receipts r where e.event_id=r.event_id and e.settled_at is null;
 get diagnostics n=row_count;
 if n<>10392 then raise exception 'incomplete close'; end if;
 raise notice 'verified % self-use receipts, zero charged',n;
end $close$;
\if :{?apply}
\else
\set apply false
\endif
\if :apply
commit;
\else
rollback;
\endif
