"""Render one atomic SQL statement for review. No database connection."""
import argparse
import hashlib
from pathlib import Path
import re

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
TARGETS = {'billing': (124, 126, 128, 133), 'payment': (122, 123, 125, 127, 129, 130, 131, 132),
           'provider-config': (134,), 'settlement': (135, 136, 137, 138), 'self-checkout': (141,), 'prepaid-discovery': (142,)}


def sources(target):
    locked = {}
    for line in (HERE / 'sources.sha256').read_text().splitlines():
        digest, path = line.split()
        if not re.fullmatch(r'sql/\d{3}_[a-z_]+\.sql', path):
            raise ValueError('Unexpected source path')
        raw = (ROOT / path).read_bytes()
        if hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError(f'Unreviewed source: {path}')
        sql = raw.decode().strip()
        if not sql.startswith('begin;') or not sql.endswith('commit;') or '$siren' in sql:
            raise ValueError(f'Unexpected transaction boundary: {path}')
        number = int(path[4:7])
        if number in locked:
            raise ValueError('Duplicate migration number')
        locked[number] = path, digest, sql[6:-7].strip()
    if sorted(locked) != list(range(122, 139)) + [141, 142]:
        raise ValueError('Incomplete migration lock')
    return [locked[n] for n in TARGETS[target]]


def render(target, database, rw=None, ro=None):
    if database != 're8ch_billing' and (target, database) != ('payment', 're8ch_payment_fixture'):
        raise ValueError('Unexpected database target')
    if target == 'provider-config':
        if rw or ro:
            raise ValueError('No login changes permitted on the provider configuration path')
        required = ','.join(f"('{path}','{digest}')" for path, digest, _ in sources('payment'))
        guard = f"""
 if exists (
   select * from (values {required}) as required(source,sha256)
   except select source,sha256 from payment.siren_schema_revisions
 ) then raise exception 'unverified Siren payment prerequisites'; end if;"""
        verify = """
 if not has_function_privilege('payment_app_ro','payment_api.payment_siren_provider_config()','EXECUTE')
    or has_function_privilege('software_event_writer','payment_api.payment_siren_provider_config()','EXECUTE')
    or exists (select from pg_proc p, lateral aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
               where p.oid='payment_api.payment_siren_provider_config()'::regprocedure
               and a.grantee=0 and a.privilege_type='EXECUTE')
    or exists (select from pg_roles where rolname='anon'
               and has_function_privilege(oid,'payment_api.payment_siren_provider_config()','EXECUTE'))
    or has_table_privilege('payment_app_ro','payment.siren_provider_config','SELECT')
    or has_table_privilege('payment_app_rw','payment.siren_provider_config','UPDATE')
    or not exists (select from payment.siren_provider_config)
 then raise exception 'invalid Siren provider configuration installation'; end if;"""
    elif target in ('settlement', 'self-checkout', 'prepaid-discovery'):
        if rw or ro:
            raise ValueError('No login changes permitted on settlement')
        guard = ''
        payment_parts = ['payment', 'provider-config']
        if target in ('self-checkout', 'prepaid-discovery'):
            payment_parts.append('settlement')
        if target == 'prepaid-discovery':
            payment_parts.append('self-checkout')
        for scope, parts in [('billing', ['billing']), ('payment', payment_parts)]:
            required = ','.join(f"('{path}','{digest}')" for part in parts for path, digest, _ in sources(part))
            guard += f"""
 if exists (
   select * from (values {required}) as required(source,sha256)
   except select source,sha256 from {scope}.siren_schema_revisions
 ) then raise exception 'unverified Siren {scope} prerequisites'; end if;"""
        verify = """
 if not exists(select from pg_trigger where tgrelid='bifurcate_metering.quotas'::regclass and tgenabled='O'
     and tgname='siren_cash_window' and tgfoid='payment.check_siren_cash_window()'::regprocedure)
    or not has_function_privilege('payment_pgrst','payment_api.siren_wallet_request(text,text,text,jsonb)','EXECUTE')
    or not has_function_privilege('software_event_writer','payment_api.siren_wallet_event(text,text,text,jsonb)','EXECUTE')
    or not has_function_privilege('payment_app_ro','payment_api.siren_checkout_quota(uuid,text[],text,text)','EXECUTE')
    or has_function_privilege('payment_pgrst','payment_api.siren_wallet_due(text,text)','EXECUTE')
    or has_function_privilege('payment_pgrst','payment_api.siren_wallet_event(text,text,text,jsonb)','EXECUTE')
    or has_table_privilege('software_event_writer','payment.siren_accounts','UPDATE')
    or has_table_privilege('payment_pgrst','payment.siren_wallet_orders','SELECT')
    or exists(select from pg_roles where rolname in ('anon','authenticated')
       and has_function_privilege(oid,'payment_api.siren_wallet_request(text,text,text,jsonb)','EXECUTE'))
 then raise exception 'Siren settlement privilege mismatch'; end if;"""
        if target in ('self-checkout', 'prepaid-discovery'):
            verify += """
 if not has_function_privilege('payment_pgrst','payment_api.siren_self_checkout(text,text,text,text,text)','EXECUTE')
    or not has_function_privilege('payment_pgrst','payment_api.siren_self_bind(uuid,text,text,text)','EXECUTE')
    or has_function_privilege('software_event_writer','payment.software_access_claim(uuid,text,text,text,text,text,text)','EXECUTE')
    or has_table_privilege('payment_pgrst','payment.siren_self_orders','SELECT')
    or exists(select from pg_proc p where p.pronamespace='payment_api'::regnamespace
      and p.proname in ('siren_self_checkout','siren_self_bind','siren_self_expire','siren_self_lookup',
                        'siren_self_prepaid','software_access_claim')
      and (has_function_privilege('anon',p.oid,'EXECUTE')
        or has_function_privilege('authenticated',p.oid,'EXECUTE')
        or has_function_privilege('payment_app_ro',p.oid,'EXECUTE')
        or has_function_privilege('software_event_writer',p.oid,'EXECUTE')<>(p.proname not in ('siren_self_checkout','siren_self_bind'))
        or has_function_privilege('payment_pgrst',p.oid,'EXECUTE')<>(p.proname in ('siren_self_checkout','siren_self_bind'))))
 then raise exception 'Siren self-checkout privilege mismatch'; end if;"""
        if target == 'prepaid-discovery':
            verify += """
 if has_function_privilege('payment_pgrst','payment.siren_wallet_request(text,text,text,jsonb)','EXECUTE')
    or has_function_privilege('software_event_writer','payment_api.siren_wallet_request(text,text,text,jsonb)','EXECUTE')
 then raise exception 'Siren wallet discovery privilege mismatch'; end if;"""
    elif target == 'payment':
        if not all(re.fullmatch(r'[a-z][a-z0-9_]{0,62}', x or '') for x in (rw, ro)) or rw == ro:
            raise ValueError('Explicit distinct payment RW and RO login roles required')
        guard = f"""
 if to_regclass('payment.payments') is null or
    (select count(*) from pg_roles where rolname in ('{rw}','{ro}') and rolcanlogin
      and not rolsuper and not rolcreaterole and not rolcreatedb)<>2
    or not pg_has_role('{rw}','payment_pgrst','SET')
    or not pg_has_role('{ro}','payment_app_ro','SET')
    or pg_has_role('{ro}','payment_app_rw','SET') then
   raise exception 'unverified payment target or authenticator';
 end if;
 perform set_config('payment.rw_authenticator','{rw}',true);"""
        verify = f"""
 if not pg_has_role('{rw}','software_event_writer','SET')
    or pg_has_role('{rw}','software_event_writer','USAGE')
    or pg_has_role('{ro}','software_event_writer','SET')
    or pg_has_role('payment_pgrst','software_event_writer','SET')
    or not has_function_privilege('payment_pgrst','payment_api.software_quota_state(text,text,text,jsonb,uuid)','EXECUTE')
    or has_function_privilege('payment_app_ro','payment_api.software_quota_state(text,text,text,jsonb,uuid)','EXECUTE')
    or not has_function_privilege('payment_pgrst','payment_api.siren_usage_checkout(uuid,text,text)','EXECUTE')
    or has_function_privilege('payment_pgrst','payment_api.import_siren_usage(jsonb)','EXECUTE')
    or has_function_privilege('payment_pgrst','payment_api.siren_usage_order(text,text,text)','EXECUTE')
    or not has_function_privilege('software_event_writer','payment_api.siren_usage_order(text,text,text)','EXECUTE')
 then raise exception 'payment role boundary mismatch'; end if;"""
    else:
        if rw or ro:
            raise ValueError('Payment logins are invalid on the billing path')
        guard = """
 if to_regclass('billing.accounts') is null or to_regclass('bifurcate_metering.quotas') is null
 then raise exception 'missing billing prerequisites'; end if;"""
        verify = """
 if not has_schema_privilege('payment_app_ro','payment_api','USAGE')
    or not has_function_privilege('payment_app_ro','payment_api.siren_consumer_quota(uuid,text[],text,text)','EXECUTE')
    or has_function_privilege('payment_app_rw','payment_api.export_siren_usage(uuid,text,text)','EXECUTE')
 then raise exception 'billing role boundary mismatch'; end if;"""

    ledger = ('billing' if target == 'billing' else 'payment') + '.siren_schema_revisions'
    bundle = f"""do $siren_bundle$
declare prior text;
begin
 if current_database()<>'{database}' or current_user<>'supabase_admin' or pg_is_in_recovery()
    or current_setting('server_version_num')::integer<160000
 then raise exception 'unexpected Siren migration target'; end if;
 perform set_config('search_path','pg_catalog,pg_temp',true);
 perform set_config('lock_timeout','5s',true);
 perform pg_advisory_xact_lock(hashtextextended('biziops-billing-schema',0));
 {guard}
 create table if not exists {ledger} (
    source text primary key, sha256 text not null, installed_at timestamptz not null default now());
 revoke all on {ledger} from public,payment_app_rw,payment_app_ro,payment_pgrst;
"""
    for path, digest, sql in sources(target):
        bundle += f"""
 select sha256 into prior from {ledger} where source='{path}';
 if found then
   if prior<>'{digest}' then raise exception 'revision conflict: {path}'; end if;
 else
   execute $siren_sql$
{sql}
$siren_sql$;
   insert into {ledger}(source,sha256) values('{path}','{digest}');
 end if;
"""
    return bundle + verify + "\nend $siren_bundle$;\n"


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('target', choices=TARGETS)
    cli.add_argument('--database', required=True)
    cli.add_argument('--rw')
    cli.add_argument('--ro')
    print(render(**vars(cli.parse_args())), end='')
