#!/usr/bin/env bash
# Isolated, Unix-socket-only fixture. No customer data or external connections.
set -euo pipefail
unset PGSERVICE PGHOSTADDR PGPORT PGUSER PGPASSWORD
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
createdb re8ch_billing
export PGDATABASE=re8ch_billing
sql() { psql -XAtq -v ON_ERROR_STOP=1 "$@"; }
sql <<'SQL'
create role re8ch_billing_owner;
create schema billing authorization re8ch_billing_owner;
set role re8ch_billing_owner;
create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text default 'CREDITS',balance int default 0);
insert into billing.accounts(owner_kind,owner_ref,balance) values ('personal',gen_random_uuid()::text,2),('organization','re8ch',0),('organization','8iops',0);
create table billing.services(service_ref text primary key,owner_tenant_ref text,lifecycle text,provider_healthy boolean,pricing_mode text);
insert into billing.services select s,'8iops','published',true,'metered' from unnest(array['8iops/agent-runtime.v1','8iops/tool-catalog.v1']) s;
create table billing.price_versions as select gen_random_uuid() id, service_ref,'CNY' currency,null::bigint fixed_amount_minor,'catalog/'||service_ref||'/successful-call-v1' source_ref,now()-interval '1 day' effective_at from billing.services;
alter table billing.price_versions add primary key(id);
create table billing.price_components as select id price_version_id,'successful_calls' meter_code,1 amount_minor,1 bundle_quantity,'call' display_unit from billing.price_versions;
create table billing.purchase_rates as select gen_random_uuid() id,'CNY' currency,1 credits_numerator,1 minor_denominator,now()-interval '1 day' effective_at;
alter table billing.purchase_rates add primary key(id);
create table billing.subscriptions as select gen_random_uuid() id, a.id account_id,v.service_ref,'re8ch' consumer_tenant_ref,'active' status,now()-interval '1 hour' starts_at,null::timestamptz ends_at from billing.services v cross join billing.accounts a where a.owner_ref='re8ch';
create table billing.entitlements as select id subscription_id,service_ref,status,starts_at,ends_at from billing.subscriptions;
create table billing.eighti_subscription_intents as select s.id subscription_id,s.service_ref,s.account_id,a.owner_ref::uuid actor,p.id price_version_id from billing.subscriptions s join billing.price_versions p using(service_ref) cross join billing.accounts a where a.owner_kind='personal';
create table billing.gnc_transfer_refs(source_ref text primary key,transfer_id uuid default gen_random_uuid());
create function billing.can_use(uuid,uuid,text[]) returns boolean language sql as $$select exists(select from billing.accounts where id=$1 and owner_kind='personal' and owner_ref=$2::text)$$;
create function billing.gnc_post(text,text,uuid,uuid,bigint) returns uuid language plpgsql as $$
declare t uuid; begin
 update billing.accounts set balance=balance-$5 where id=$3 and balance>=$5;
 if not found then raise exception 'insufficient'; end if;
 update billing.accounts set balance=balance+$5 where id=$4;
 insert into billing.gnc_transfer_refs values($2) returning transfer_id into t;
 return t;end$$;
create function billing.allocate_revenue(text,text,uuid,bigint,timestamptz) returns jsonb language sql as $$
select jsonb_build_object('providerCredits',$4,'platformCredits',0,'providerTransferId',billing.gnc_post('settle',$1||':provider',$3,(select id from billing.accounts where owner_ref='8iops'),$4))$$;
SQL
{
 echo 'set role re8ch_billing_owner;'
 sed -n '/^create table billing.usage_events (/,/^);/p; /^create table billing.usage_charges (/,/^);/p' sql/055_billing*
 sed -n '/^create table billing.usage_ratings (/,/^);/p' sql/059_billing*
} | sql
sql <<'SQL'
insert into billing.usage_events(event_id,service_ref,account_id,meter_code,quantity,period_start,period_end,evidence_sha256,source_kind)
select prefix||service_ref,service_ref,account_id,'successful_calls',1,now()-interval '1 minute',now()-interval '1 minute'+interval '1 microsecond',encode(sha256(convert_to(service_ref,'UTF8')),'hex'),'platform_gateway'
from billing.subscriptions cross join unnest(array['re8ch:8i-read-acceptance-v1:','unrelated:']) prefix;
SQL
script=operations/billing-acceptance/settle_pair.sql
approval=$(sql <<'SQL'
set timezone='UTC';
select jsonb_object_agg(e.service_ref,encode(sha256(convert_to(jsonb_build_array(e.event_id,e.evidence_sha256,e.period_start,e.period_end,i.subscription_id,i.price_version_id,r.id)::text,'UTF8')),'hex'))
 || jsonb_build_object('expires',floor(extract(epoch from now()))+600,'actorWalletPair',min(encode(sha256(convert_to(jsonb_build_array(i.actor,a.id,i.account_id)::text,'UTF8')),'hex')))
from billing.usage_events e join billing.eighti_subscription_intents i using(service_ref) join billing.accounts a on a.owner_ref=i.actor::text cross join billing.purchase_rates r where e.event_id like 're8ch:%';
SQL
)
sed "s|'{}'::jsonb|'$approval'::jsonb|" "$script" >"$PGHOST/pair.sql"
reject() {
  if sql -f "$1" >"$PGHOST/result" 2>&1; then echo 'unexpected approval'; exit 1; fi
}
reject "$script"
snapshot() {
  sql -c "select (select string_agg(balance::text,',' order by owner_kind,owner_ref) from billing.accounts), (select count(*) from billing.gnc_transfer_refs),(select count(*) from billing.usage_charges),(select count(*) from billing.usage_ratings),(select count(*) from billing.usage_events where settled_at is not null);"
}
initial=$(snapshot)
for mutation in "update billing.entitlements set status='revoked' where service_ref='8iops/tool-catalog.v1'" "update billing.accounts set balance=0 where owner_kind='personal'" "update billing.accounts set owner_ref='other' where owner_ref='re8ch'" "update billing.usage_events set evidence_sha256=repeat('a',64) where service_ref='8iops/tool-catalog.v1'" "update billing.price_components set amount_minor=2" "delete from billing.usage_events where service_ref='8iops/tool-catalog.v1'"; do
  sed "/^DO /i\\
$mutation;
" "$PGHOST/pair.sql" >"$PGHOST/bad.sql"
  reject "$PGHOST/bad.sql"
  test "$(snapshot)" = "$initial"
done
sql -f "$PGHOST/pair.sql"
test "$(snapshot)" = '2,0,0|3|2|2|2'
reject "$PGHOST/pair.sql"
test "$(snapshot)" = '2,0,0|3|2|2|2'
test "$(sql -c "select count(*) from billing.usage_events where settled_at is not null and event_id like 'unrelated:%'")" = 0
echo 'PASS disabled, revoked, insufficient, wrong wallet, tampered second receipt, repricing, missing event, atomic transfer, exact pair, no replay, unrelated queue untouched'
