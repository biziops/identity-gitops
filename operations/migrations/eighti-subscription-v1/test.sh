#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
createdb re8ch_billing
export PGDATABASE=re8ch_billing
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
{
  echo 'create role re8ch_billing_owner; grant create on database re8ch_billing to re8ch_billing_owner; set role re8ch_billing_owner; create schema billing;
    create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text);'
  sed -n '/^create table billing.services (/,/^);/p' sql/055_billing*
  sed -n '/^create table billing.price_versions (/,/^);/p; /^create table billing.price_components (/,/^);/p' sql/055_billing*
  echo "create table billing.purchase_rates(currency text,credits_numerator int,minor_denominator int,effective_at timestamptz);
        insert into billing.purchase_rates values ('CNY',2,1,now());"
} | sql
sql <<'SQL'
create role anon; create role authenticated; create role service_role; create role biziops_ledger_writer;
create schema payment_api authorization re8ch_billing_owner;
create schema native_ledger authorization re8ch_billing_owner;
set role re8ch_billing_owner;
create function billing.tenant_can_manage(text,text[]) returns boolean language sql as 'select false';
create table billing.service_quotes(id uuid primary key,account_id uuid,idempotency_key text);
update billing.purchase_rates set credits_numerator=1;
create function payment_api.billing_service_quote_reserve_idempotent(uuid,uuid,text[],text,text,timestamptz,text)
returns jsonb language sql as $$select '{"fixture":"fixed"}'::jsonb$$;
SQL
{
 echo 'set role re8ch_billing_owner;'
 sed -n '/^create table billing.service_dependencies (/,/^);/p; /^create table billing.subscriptions (/,/^);/p; /^create table billing.entitlements (/,/^);/p' sql/059_billing*
 sed -n '/^create view native_ledger.market /,/^grant select,insert/p' sql/098_billing_market.sql
} | sql
python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-services-v1/release.py')['render']())" | sql
sql -c 'create role supabase_admin; grant re8ch_billing_owner to supabase_admin with inherit false, set true;'
{
 echo 'set session authorization supabase_admin;'
 python3 -c "import yaml; print(next(yaml.safe_load_all(open('clusters/re8ch/eighti-subscription.yaml')))['data']['migration.sql'])"
} | sql
sql <<'SQL'
insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','re8ch','CREDITS'),('organization','8iops','CREDITS');
do $$
declare
 actor uuid:=gen_random_uuid(); wallet uuid; wrong_wallet uuid; payload jsonb; reply jsonb; reserved jsonb;
 svc text; confirmed jsonb;
begin
 select id into wallet from billing.accounts where owner_ref='re8ch';
 select id into wrong_wallet from billing.accounts where owner_ref='8iops';
 foreach svc in array array['8iops/agent-runtime.v1','8iops/tool-catalog.v1'] loop
  payload:=jsonb_build_array(wallet,svc,repeat('a',64),now()+interval '10 minutes','trial:'||svc);
  begin
    insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','reserve',payload);
    raise exception 'paused offer accepted';
  exception when no_data_found then null; end;
  update billing.services set provider_healthy=true,lifecycle='published' where service_ref=svc;
  begin
    insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','reserve',jsonb_set(payload,'{0}',to_jsonb(wrong_wallet)));
    raise exception 'foreign wallet accepted';
  exception when insufficient_privilege then null; end;
  insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','reserve',payload) returning result into reserved;
  insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','reserve',payload) returning result into reply;
  assert reply=reserved and reply->>'credits_amount'='0' and reply->>'status'='reserved';
  begin
    insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','reserve',jsonb_set(payload,'{2}',to_jsonb(repeat('b',64))));
    raise exception 'idempotency collision accepted';
  exception when unique_violation then null; end;
  payload:=jsonb_build_array(reserved->>'id');
  begin
    insert into native_ledger.market(actor,tenant,op,args) values(actor,'8iops','confirm',payload);
    raise exception 'wrong tenant accepted';
  exception when insufficient_privilege then null; end;
  begin
    insert into native_ledger.market(actor,tenant,op,args) values(gen_random_uuid(),'re8ch','confirm',payload);
    raise exception 'wrong actor accepted';
  exception when insufficient_privilege then null; end;
  begin
    update billing.purchase_rates set credits_numerator=2;
    insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','confirm',payload);
    raise exception 'changed rate accepted';
  exception when no_data_found then null; end;
  insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','confirm',payload) returning result into confirmed;
  insert into native_ledger.market(actor,tenant,op,args) values(actor,'re8ch','confirm',payload) returning result into reply;
  assert reply=confirmed and reply->>'status'='settled' and reply->>'subscription_id' is not null;
 end loop;
 assert (select count(*)=2 from billing.subscriptions where account_id=wallet and consumer_tenant_ref='re8ch' and status='active' and quote_id is null);
 assert (select count(*)=2 from billing.entitlements where status='active');
 assert (select count(*)=2 from billing.accounts);
 assert not exists(select from billing.service_quotes);
 insert into native_ledger.market(actor,tenant,op,args)
 values(actor,'re8ch','reserve',jsonb_build_array(wallet,'fixed',repeat('a',64),now()+interval '10 minutes','other-key'))
 returning result into reply;
 assert reply->>'fixture'='fixed';
end $$;
SQL
