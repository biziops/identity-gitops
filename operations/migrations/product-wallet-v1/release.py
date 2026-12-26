"""Render 143 only. Pipe through psql -X -v ON_ERROR_STOP=1 on the primary."""
import argparse
from hashlib import sha256
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
DIGEST, SOURCE = (HERE / "sources.sha256").read_text().split()
RAW = (ROOT / SOURCE).read_bytes()
if SOURCE != "sql/143_product_wallet.sql" or sha256(RAW).hexdigest() != DIGEST:
    raise ValueError("143 source mismatch")
body = RAW.decode()
if not body.startswith("begin;\n") or not body.endswith("commit;\n") or "$wallet_sql$" in body:
    raise ValueError("unexpected SQL boundary")
body = body.removeprefix("begin;\n").removesuffix("commit;\n")
PINS = (HERE.parent / "siren-commerce-v1/sources.sha256").read_text().splitlines()
pins = [(line.split()[1], line.split()[0]) for line in PINS if "sql/141_" in line or "sql/142_" in line]
if len(pins) != 2:
    raise ValueError("missing prerequisite pins")
required = ",".join(f"('{path}','{digest}')" for path, digest in pins)

guard = f"""
set local role supabase_admin;
set local search_path=pg_catalog,pg_temp;
set local lock_timeout='4s';
set local statement_timeout='30s';
do $guard$
begin
 if current_database()<>'re8ch_billing' or current_user<>'supabase_admin' or pg_is_in_recovery()
    or current_setting('server_version_num')::integer<160000
    or not has_table_privilege(current_user,'billing.usage_events','TRIGGER')
    or not has_table_privilege(current_user,'billing.usage_events','SELECT')
    or not has_table_privilege(current_user,'billing.usage_events','UPDATE')
    or not has_table_privilege(current_user,'billing.accounts','SELECT')
    or not has_table_privilege(current_user,'billing.services','SELECT')
    or exists(values {required} except select source,sha256 from payment.siren_schema_revisions)
 then raise exception 'wrong target, prerequisites or installer privileges'; end if;
end $guard$;
"""
install = f"""
do $install$
declare prior text;
begin
 perform pg_advisory_xact_lock(hashtextextended('biziops-billing-schema',0));
 select sha256 into prior from payment.siren_schema_revisions where source='{SOURCE}';
 if found then
  if prior<>'{DIGEST}' then raise exception '143 revision conflict'; end if;
 else
  execute $wallet_sql$
{body}
$wallet_sql$;
  insert into payment.siren_schema_revisions(source,sha256) values('{SOURCE}','{DIGEST}');
 end if;
end $install$;
"""
verify = f"""
do $verify$
begin
 if not exists(select from payment.siren_schema_revisions where source='{SOURCE}' and sha256='{DIGEST}')
    or (select count(*) from payment.product_plans)<>3
    or not exists(select from pg_trigger where tgrelid='billing.usage_events'::regclass
      and tgname='product_meter' and tgfoid='payment.product_meter()'::regprocedure and tgenabled='O')
    or not has_function_privilege('payment_pgrst','payment_api.product_checkout(text,text,text,text,boolean)','EXECUTE')
    or has_function_privilege('payment_pgrst','payment_api.product_prepaid(text,text,uuid,text,text,text,text,integer,text,text)','EXECUTE')
    or not has_function_privilege('software_event_writer','payment_api.product_prepaid(text,text,uuid,text,text,text,text,integer,text,text)','EXECUTE')
    or has_function_privilege('software_event_writer','payment_api.product_bind(text,text,uuid,text)','EXECUTE')
    or has_function_privilege('payment_pgrst','payment.product_debit(text,text,text,bigint,timestamptz)','EXECUTE')
    or has_table_privilege('payment_pgrst','payment.product_orders','SELECT')
    or payment.product_ledger_ready('admin') is not false
 then raise exception '143 verification failed'; end if;
end $verify$;
select source,sha256,installed_at from payment.siren_schema_revisions where source='{SOURCE}';
"""


def render(mode):
    if mode in ("preflight", "verify"):
        return "begin read only;\n" + guard + (verify if mode == "verify" else "") + "rollback;"
    return "begin;\n" + guard + install + verify + ("commit;" if mode == "apply" else "rollback;")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("preflight", "rehearse", "apply", "verify"))
    print(render(parser.parse_args().mode))
