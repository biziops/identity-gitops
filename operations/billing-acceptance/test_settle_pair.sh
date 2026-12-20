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
create role anon; create role authenticated; create role service_role;
create role payment_app_ro; create role payment_app_rw;
create schema billing authorization re8ch_billing_owner;
set role re8ch_billing_owner;
create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text default 'CREDITS',unique(owner_kind,owner_ref,unit));
insert into billing.accounts(owner_kind,owner_ref) values ('personal',gen_random_uuid()::text),('organization','re8ch'),('system','issuance');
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
create table billing.credit_units(unit text primary key,minor_scale int);
insert into billing.credit_units values ('CREDITS',0);
create table billing.platform_fee_versions as select now()-interval '1 day' effective_at,1000 basis_points;
create function billing.can_use(uuid,uuid,text[]) returns boolean language sql as $$select exists(select from billing.accounts where id=$1 and owner_kind='personal' and owner_ref=$2::text)$$;
SQL
sql -f sql/081_billing_gnucash_schema.sql
sql <<'SQL'
alter sequence billing.gnc_post_sequence owner to re8ch_billing_owner;
update billing.gnc_book_control set writer='gnucash-sql-serializable';
begin transaction isolation level serializable;
do $$begin
 perform billing.gnc_post('purchase','fixture-opening',(select id from billing.accounts where owner_ref='issuance'),(select id from billing.accounts where owner_kind='personal'),2);
end$$;
commit;
SQL
{
 echo 'set role re8ch_billing_owner;'
 sed -n '/^create table billing.usage_events (/,/^);/p; /^create table billing.usage_charges (/,/^);/p' sql/055_billing*
 sed -n '/^create table billing.usage_ratings (/,/^);/p' sql/059_billing*
 # Apply the same writer rename as the GnuCash cutover in SQL 082.
 sed -n '/^create table billing.revenue_allocations (/,/^);/p; /^create or replace function billing.allocate_revenue(/,/^end \$\$;/p' sql/059_billing* | sed 's/billing.omni_post/billing.gnc_post/g;s/billing.omni_transfer_refs/billing.gnc_transfer_refs/g'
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
  sql -c "select (select string_agg(billing.gnc_balance(id)::text,',' order by owner_kind,owner_ref) from billing.accounts where owner_kind<>'system'), (select count(*) from billing.gnc_transfer_refs),(select count(*) from billing.usage_charges),(select count(*) from billing.usage_ratings),(select count(*) from billing.usage_events where settled_at is not null);"
}
initial=$(snapshot)
for invalid in "jsonb_set('$approval'::jsonb,'{expires}','1')" "'$approval'::jsonb - 'actorWalletPair'"; do
  sed "s|'{}'::jsonb|$invalid|" "$script" >"$PGHOST/invalid.sql"
  reject "$PGHOST/invalid.sql"
  test "$(snapshot)" = "$initial"
done
for mutation in \
  "update billing.entitlements set status='revoked' where service_ref='8iops/tool-catalog.v1'" \
  "select billing.gnc_post('adjustment','test-drain',(select id from billing.accounts where owner_kind='personal'),(select id from billing.accounts where owner_ref='issuance'),2)" \
  "update billing.accounts set owner_ref='other' where owner_ref='re8ch'" \
  "update billing.usage_events set evidence_sha256=repeat('a',64) where service_ref='8iops/tool-catalog.v1'" \
  "update billing.price_components set amount_minor=2" \
  "delete from billing.usage_events where service_ref='8iops/tool-catalog.v1'"; do
  sed "/^DO /i\\
$mutation;
" "$PGHOST/pair.sql" >"$PGHOST/bad.sql"
  reject "$PGHOST/bad.sql"
  test "$(snapshot)" = "$initial"
done
sql -f "$PGHOST/pair.sql"
test "$(snapshot)" = '2,0,0|4|2|2|2'
reject "$PGHOST/pair.sql"
test "$(snapshot)" = '2,0,0|4|2|2|2'
test "$(sql -c "select count(*) from billing.usage_events where settled_at is not null and event_id like 'unrelated:%'")" = 0
test "$(sql -c "select count(*) from billing.revenue_allocations where tenant_ref='8iops' and recipient_kind='provider' and credits_amount=1 and status='settled'")" = 2
test "$(sql -c "select count(*) from billing.gnc_transfer_refs where source_ref='re8ch:8i-read-acceptance-v1:funding' and amount=2 and kind='adjustment'")" = 1
echo 'PASS disabled, revoked, insufficient, wrong wallet, tampered second receipt, repricing, missing event, atomic transfer, exact pair, no replay, unrelated queue untouched'
