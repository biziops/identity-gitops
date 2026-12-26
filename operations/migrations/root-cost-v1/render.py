"""Guard the exact wallet read definition. Retain owner and grants."""
import argparse
import hashlib
from pathlib import Path

here = Path(__file__).resolve().parent
source = (here.parents[2] / 'sql/090_service_statements.sql').read_text()
signature = 'payment_api.billing_wallets(p_actor uuid,p_tenants text[])'
definition = source.split('create function ' + signature, 1)[1].split('$$')
base = definition[1]
projection = (here.parent / 'catalog-flow-v1' / 'projection.sql').read_text()
updated = base.replace("select doc||jsonb_build_object('periods',",
                       "select doc||jsonb_build_object('organizationFlow',(" + projection + "),'periods',")
if updated == base or '$$' in projection:
    raise ValueError('unexpected SQL template')
base = updated
query = (here / 'report.sql').read_text().rstrip().removesuffix(';')
projection = """'rootCosts',coalesce((select jsonb_agg(to_jsonb(line) - 'digest' - 'evidence'
 || jsonb_build_object('payer','re8ch','provider','admin','basis','management','currency','CNY',
 'cny',line.cny::text,'exact_credits',line.exact_credits::text) order by start_shanghai desc,ref)
 from (""" + query + """) line where p_tenants && array['admin','re8ch']::text[]),'[]'),"""
updated = base.replace("'organizationFlow',(", projection + "'organizationFlow',(")
if updated == base or '$$' in projection:
    raise ValueError('unexpected projection')
parser = argparse.ArgumentParser()
parser.add_argument('mode', choices=['preview', 'apply', 'restore'])
mode = parser.parse_args().mode
old, new = (updated, base) if mode == 'restore' else (base, updated)
print(f"""\\set ON_ERROR_STOP on
begin;
set local lock_timeout='2s';
set local statement_timeout='10s';
set local role re8ch_billing_owner;
do $check$ begin
 if current_database()<>'re8ch_billing' or pg_is_in_recovery() or
 (select sha256(convert_to(prosrc,'UTF8')) from pg_proc where oid='payment_api.billing_wallets(uuid,text[])'::regprocedure)
 is distinct from decode('{hashlib.sha256(old.encode()).hexdigest()}','hex')
 then raise exception 'unexpected target or wallet revision'; end if;
end $check$;
create or replace function {signature}{definition[0]}$$""".rstrip() + new + '$$;')
if mode != 'restore':
    print((here / 'verify.sql').read_text())
print('rollback;' if mode == 'preview' else 'commit;')
