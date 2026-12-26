"""Customer-local GnuCash custody for live checks. No cash and no replica database.

Call recover_books once under the customer execution lock. Each open must have a
finally close, even if the HTTP process exits unexpectedly. A compensated close
restores balances but MUST NOT count as a passing check.
"""
import json
from pathlib import Path
import subprocess
import time
import uuid


ROOT = Path(__file__).resolve().parent
UNIT = 'HOTCHECK'
BILLING = 're8ch_billing'
IDENTITY = 're8ch_identity'


def _require(ok, message):
    if not ok:
        raise RuntimeError(message)


def _query(db, sql, *, write=False):
    _require(db == BILLING or (db == IDENTITY and not write), 'untrusted database')
    start = ('begin isolation level serializable;' if write else 'begin read only;')
    script = start + """
      set local search_path=pg_catalog,pg_temp;
      set local lock_timeout='3s';
      set local statement_timeout='15s';
    """ + sql + '\ncommit;'
    for attempt in range(3):
        result = subprocess.run(['runuser','-u','postgres','--','psql','-XAtq',
                                 '-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-d',db],
                                input=script, text=True, capture_output=True, timeout=45)
        if not result.returncode:
            return json.loads(result.stdout)
        if not any(code in result.stderr for code in ('40001:', '40P01:', '55P03:')):
            break
        time.sleep(0.2 * (attempt + 1))
    # Do not propagate query arguments, raw SQL or ledger identifiers.
    code = next((line.split('ERROR:',1)[1].strip()[:5]
                 for line in result.stderr.splitlines() if 'ERROR:' in line), 'local')
    raise RuntimeError('assurance DB transaction failed: ' + code)


def _script(name, **values):
    body = (ROOT / ('ledger_' + name + '.sql')).read_text()
    for k, v in values.items():
        body = body.replace('@'+k+'@',str(uuid.UUID(str(v))))
    return body


_GUARD = """
do $$
begin
  perform pg_advisory_xact_lock(hashtextextended('biziops-hotcheck-custody-v1',0));
  if (select writer from billing.gnc_book_control) is distinct from 'gnucash-sql-serializable'
     or not exists(select from billing.credit_units where unit='HOTCHECK' and minor_scale=0 and not active)
     or (select count(*) from pg_constraint where
         (conrelid,conname) in (('billing.funds_pool_accounts'::regclass,'hotcheck_no_pool'),
                               ('billing.credit_exchange_quotes'::regclass,'hotcheck_no_quote'),
                               ('billing.credit_units'::regclass,'hotcheck_internal_only')))<>3
     or exists(select from billing.funds_pool_accounts where unit='HOTCHECK')
     or exists(select from billing.credit_exchange_quotes where 'HOTCHECK' in (from_unit,to_unit))
     or exists(select from pg_roles where rolname in
        ('authenticated','anon','service_role','payment_app_ro','payment_app_rw')
        and (has_schema_privilege(rolname,'biziops_hot_ledger','usage')
             or has_table_privilege(rolname,'billing.accounts','insert')
             or has_table_privilege(rolname,'billing.credit_units','update')
             or has_function_privilege(rolname,'billing.gnc_post(text,text,uuid,uuid,bigint)','execute')))
     then raise exception 'invalid assurance custody'; end if;
end $$;
"""


def bootstrap(db):
    installed = _query(db, "select to_json(to_regclass('biziops_hot_ledger.runs') is not null);")
    prefix = '' if installed else _script('bootstrap')
    return _query(db, prefix + _GUARD + 'select to_json(true);', write=True)


def open_book(db, consumer_uuid, provider_uuid):
    buyer, seller = [str(uuid.UUID(str(v))) for v in (consumer_uuid, provider_uuid)]
    _require(buyer != seller and db == BILLING, 'invalid assurance subjects or database')
    ok = _query(IDENTITY, f"""
      select to_json(count(*)=2) from auth.users
      where id in ('{buyer}','{seller}') and role='authenticated' and not coalesce(is_super_admin,false)
        and deleted_at is null and created_at between now()-interval '20 minutes' and now()
        and email ~ '^biziops-222-[0-9a-f]{{32}}@example[.]invalid$';
    """)
    _require(ok, 'expected two fresh ordinary assurance actors')
    return _query(db, _GUARD + _script('open', buyer=buyer, seller=seller), write=True)


def close_book(db, book):
    _require(book['unit'] == UNIT, 'invalid assurance denomination')
    return _query(db, _GUARD + _script('close', consumer=book['consumer'],
                                       provider=book['provider']), write=True)


def recover_books(db):
    bootstrap(db)
    books = _query(db, """
        select coalesce(json_agg(json_build_object('unit','HOTCHECK','consumer',consumer,
                   'provider',provider)),'[]'::json) from biziops_hot_ledger.runs
        where finished is null;
    """)
    return [close_book(db, book) for book in books]
