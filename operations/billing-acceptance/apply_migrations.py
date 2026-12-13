"""Apply checked supplier Billing SQL on the authorized database host.

Uses the existing local PostgreSQL peer operator, never Kubernetes delivery or
an application credential. Each source hash and its SQL commit atomically.
"""
import argparse
import hashlib
from pathlib import Path
import re
import subprocess


def apply(database, paths):
    if database!='re8ch_billing' and not re.fullmatch(r'biziops_(?:accept|migrate)_222_[a-zA-Z0-9_]+',database):
        raise ValueError('database is outside the explicit Billing migration boundary')
    for path in paths:
        if path.name not in ('076_billing_internal_credit_units.sql','077_bifurcate_models_measurements.sql','078_billing_replica_read_snapshots.sql','079_billing_exact_credit_rationals.sql','080_billing_pool_treasury.sql','081_billing_gnucash_schema.sql','082_billing_gnucash_cutover.sql','083_billing_identity_wallet_projection.sql','085_bifurcate_occupancy.sql','086_occupancy_cutover.sql','087_service_metering.sql','088_catalog_books.sql','089_personal_journal.sql','090_service_statements.sql','091_billing_native_positions.sql'):
            raise ValueError('migration outside the reviewed #222 set')
        raw=path.read_bytes();digest=hashlib.sha256(raw).hexdigest()
        sql=raw.decode()
        sql=re.sub(r'^begin(?: transaction isolation level serializable)?;\s*','',sql,flags=re.M|re.I)
        sql=re.sub(r'^commit;\s*$','',sql,flags=re.M|re.I)
        header="""begin isolation level serializable;
select pg_advisory_xact_lock(hashtextextended('biziops-billing-schema',0));
create table if not exists billing.schema_revisions(name text primary key,sha256 text not null check(sha256~'^[0-9a-f]{64}$'),applied_at timestamptz not null default now());
alter table billing.schema_revisions owner to re8ch_billing_owner;
revoke all on billing.schema_revisions from public;
"""
        check=subprocess.run(['sudo','-u','postgres','psql','-XAt','-v','ON_ERROR_STOP=1','-d',database],input=header+
            "select sha256 from billing.schema_revisions where name='"+path.name+"';rollback;",text=True,capture_output=True,check=True)
        existing=[s for s in check.stdout.splitlines() if re.fullmatch('[0-9a-f]{64}',s)]
        if existing:
            if existing!=[digest]:raise ValueError('applied migration digest changed')
            continue
        # The transaction repeats the guard under the same advisory lock. A
        # concurrent identical attempt exits rather than executing DDL twice.
        guard="do $$ begin if exists(select 1 from billing.schema_revisions where name='"+path.name+"') then raise exception 'migration already applied; read back before retry';end if;end $$;\n"
        payload=header+guard+"select set_config('biziops.migration_sha','"+digest+"',true);\n"+sql+"\ninsert into billing.schema_revisions(name,sha256) values('"+path.name+"','"+digest+"');commit;"
        result=subprocess.run(['sudo','-u','postgres','psql','-X','-v','ON_ERROR_STOP=1','-d',database],input=payload,text=True,capture_output=True)
        if result.returncode:raise RuntimeError(result.stderr[-1500:])
        print(path.name+' '+digest+' applied',flush=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--database',required=True);parser.add_argument('paths',type=Path,nargs='+')
    args=parser.parse_args();apply(args.database,args.paths)
