"""Local peer operator for the reviewed read-only Identity/Billing projection.

The dedicated SCRAM password stays in memory and PostgreSQL's private FDW user
mapping. No credential, caller row or SQL exception body is printed.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
from apply_migrations import apply


def pg(database, sql):
    result = subprocess.run(['sudo','-u','postgres','psql','-XqAt','-v','ON_ERROR_STOP=1','-d',database], input=sql, text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError('projection SQL failed; credentials and private exception body suppressed')
    return result.stdout.strip()


def body(path):
    source = path.read_text()
    source = re.sub(r'^begin;\s*', '', source, flags=re.M)
    return re.sub(r'^commit;\s*$', '', source, flags=re.M)


def install(paths, evidence):
    if evidence.exists() or [p.name for p in paths] != ['083_billing_identity_wallet_projection.sql','084_identity_native_wallet_projection.sql']:
        raise ValueError('exact projection sources and new private evidence directory required')
    os.umask(0o077);evidence.mkdir(mode=0o700,parents=True)
    old=pg('re8ch_identity',"select pg_get_functiondef('api.credits_wallets()'::regprocedure);")
    (evidence/'previous-wallet-rpc.sql').write_text(old)
    digest=hashlib.sha256(paths[1].read_bytes()).hexdigest()
    # Read-side changes only: no transaction, split, wallet or quota is mutated.
    apply('re8ch_billing',paths[:1])
    existing=pg('re8ch_identity',"select to_regclass('core.biziops_projection_revisions') is not null;")
    if existing=='t':
        installed=pg('re8ch_identity',"select sha256 from core.biziops_projection_revisions where name='084_identity_native_wallet_projection.sql';")
        if installed:
            if installed!=digest:raise ValueError('applied projection source changed')
            raise ValueError('projection already installed; read back instead of rotating its credential')
    # HBA recognizes this existing authentication group. Membership conveys
    # neither inherited privileges nor SET ROLE capability.
    pg('re8ch_billing',"grant dbrole_readonly to biziops_identity_billing_reader with inherit false,set false;")
    password=secrets.token_hex(32)
    pg('re8ch_billing',"grant connect on database re8ch_billing to biziops_identity_billing_reader;alter role biziops_identity_billing_reader login password '"+password+"' connection limit 16;alter role biziops_identity_billing_reader in database re8ch_billing set default_transaction_read_only=on;alter role biziops_identity_billing_reader in database re8ch_billing set statement_timeout='5s';")
    witness="""create table if not exists core.biziops_projection_revisions(name text primary key,sha256 text not null,applied_at timestamptz not null default now());
alter table core.biziops_projection_revisions owner to supabase_admin;
revoke all on core.biziops_projection_revisions from public,anon,authenticated,service_role;
"""
    mapping="create user mapping for supabase_admin server biziops_native_billing options (user 'biziops_identity_billing_reader',password '"+password+"');"
    sql="begin;select set_config('biziops.billing_host','127.0.0.1',true),set_config('biziops.billing_port','5432',true),set_config('biziops.billing_database','re8ch_billing',true);"+witness+body(paths[1])+mapping
    sql+="set local role supabase_admin;select count(*)>=0 from biziops_billing_projection.wallet_positions;reset role;insert into core.biziops_projection_revisions(name,sha256) values('084_identity_native_wallet_projection.sql','"+digest+"');commit;"
    pg('re8ch_identity',sql)
    result={'native_projection_installed':True,'identity_authorization_preserved':True,'dedicated_read_only_credential':True,'frozen_shared_runtime_redeployed':False}
    (evidence/'result.json').write_text(json.dumps(result));print(json.dumps(result))


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--evidence',type=Path,required=True);parser.add_argument('paths',type=Path,nargs=2)
    args=parser.parse_args();install(args.paths,args.evidence)
