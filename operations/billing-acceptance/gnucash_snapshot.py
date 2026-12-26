"""Export one consistent native book snapshot, verify with GnuCash, and close it.

Local peer operator only. Raw positions and native XML remain private. No client
credential, external listener, production application-engine session or cash move.
"""
import argparse
import grp
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess


def command(argv,**kw):
    p=subprocess.run(argv,capture_output=True,**kw)
    if p.returncode:raise RuntimeError('snapshot command failed; inspect private operator log')
    return p.stdout


def snapshot(database,root,sql_source):
    if database!='re8ch_billing' and not re.fullmatch(r'biziops_(?:accept|migrate)_222_[a-zA-Z0-9_]+',database):raise ValueError('database outside approved book boundary')
    if root.exists():raise ValueError('snapshot output must be new')
    os.umask(0o077);root.mkdir(mode=0o700,parents=True)
    errors=(root/'operator.log').open('wb')
    p=subprocess.Popen(['sudo','-u','postgres','psql','-XqAt','-v','ON_ERROR_STOP=1','-d',database],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=errors,text=True)
    try:
        p.stdin.write('begin isolation level repeatable read read only;select pg_export_snapshot();\n');p.stdin.flush();snapshot_id=p.stdout.readline().strip()
        if not re.fullmatch(r'[0-9A-Fa-f-]+',snapshot_id):raise RuntimeError('snapshot export failed')
        query="""select json_build_object('positions',(select coalesce(json_agg(json_build_object('guid',m.account_guid,'atoms',billing.gnc_balance(a.id)::text,'fraction',power(10,u.minor_scale)::integer)),'[]'::json) from billing.accounts a join billing.gnc_accounts m on m.billing_account_id=a.id join billing.credit_units u on u.unit=a.unit),'transactions',(select count(*) from gnucash.transactions),'source_count',(select count(*) from billing.gnc_transfer_refs),'all_sources_valid',not exists(select 1 from billing.gnc_transfer_refs where not billing.gnc_transfer_valid(transfer_id)));
"""
        p.stdin.write(query);p.stdin.flush();expected=json.loads(p.stdout.readline())
        if not expected['all_sources_valid'] or expected['source_count']!=expected['transactions']:raise ValueError('canonical source reconciliation failed')
        with (root/'book-data.sql').open('wb') as out:
            r=subprocess.run(['sudo','-u','postgres','pg_dump','--data-only','--no-owner','--no-privileges','-n','gnucash','--snapshot='+snapshot_id,database],stdout=out,stderr=errors)
            if r.returncode:raise RuntimeError('native snapshot dump failed')
    finally:
        if p.poll() is None:
            p.stdin.write('rollback;\n\\q\n');p.stdin.flush();p.wait(timeout=10)
    name='biziops_gnucash_snapshot_'+secrets.token_hex(6)
    command(['sudo','-u','postgres','createdb','--template=template0',name])
    (root/'snapshot.json').write_text(json.dumps({'database':name,'source':database,'purpose':'native-book-snapshot'}))
    try:
        ddl=sql_source.read_text().split('insert into gnucash.versions(')[0]+'\ncommit;'
        command(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-d',name],input=ddl,text=True)
        command(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-d',name],input=(root/'book-data.sql').read_bytes())
        command(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-d',name],input='drop schema public;alter schema gnucash rename to public;',text=True)
        pg=grp.getgrnam('postgres');os.chown(root,0,pg.gr_gid);root.chmod(0o710)
        witness=root/'positions.json';witness.write_text(json.dumps(expected));os.chown(witness,0,pg.gr_gid);witness.chmod(0o640)
        engine=root/'engine';engine.mkdir(mode=0o700);os.chown(engine,__import__('pwd').getpwnam('postgres').pw_uid,pg.gr_gid)
        script=root/'engine-check.py';shutil.copyfile(Path(__file__).with_name('gnucash_engine_check.py'),script);script.chmod(0o644)
        with (root/'engine.log').open('wb') as log:
            r=subprocess.run(['sudo','-u','postgres','env','GSETTINGS_BACKEND=memory','LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu/gnucash','/usr/bin/python3',str(script),'--database',name,'--expected',str(witness),'--xml',str(engine/'book.xml.gnucash')],stdout=log,stderr=log)
            if r.returncode:raise RuntimeError('native engine snapshot verification failed; inspect private log')
        shutil.copyfile(engine/'book.xml.gnucash',root/'book.xml.gnucash');(root/'book.xml.gnucash').chmod(0o600)
        result={'consistent_snapshot':True,'native_engine_balances_match':True,'native_xml_roundtrip':True,'source_reconciliation':True,'private_data_published':False}
        (root/'result.json').write_text(json.dumps(result));print(json.dumps(result))
    finally:
        command(['sudo','-u','postgres','dropdb','--force',name])
        errors.close()


if __name__=='__main__':
    a=argparse.ArgumentParser();a.add_argument('--database',required=True);a.add_argument('--output',type=Path,required=True);a.add_argument('--schema',type=Path,required=True);p=a.parse_args();snapshot(p.database,p.output,p.schema)
