"""Private pre-cutover backup/restore rehearsal. Never serve the restored database."""
import argparse
import hashlib
import grp
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
from apply_migrations import apply
from gnucash_snapshot import snapshot

LEGACY_HASH="""encode(sha256(convert_to(jsonb_build_object('accounts',(select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]'::jsonb) from billing.accounts a),'units',(select coalesce(jsonb_agg(to_jsonb(u) order by unit),'[]'::jsonb) from billing.credit_units u),'sources',(select coalesce(jsonb_agg(to_jsonb(r) order by source_ref),'[]'::jsonb) from billing.omni_transfer_refs r))::text,'UTF8')),'hex')"""


def pg(database,sql):
    r=subprocess.run(['sudo','-u','postgres','psql','-XqAt','-v','ON_ERROR_STOP=1','-d',database],input=sql,text=True,capture_output=True)
    if r.returncode:raise RuntimeError('private rehearsal SQL failed; inspect operator evidence')
    return r.stdout.strip()


def rehearse(root,paths):
    if root.exists():raise ValueError('backup output must be new')
    os.umask(0o077);root.mkdir(mode=0o700,parents=True);log=(root/'operator.log').open('wb')
    p=subprocess.Popen(['sudo','-u','postgres','psql','-XqAt','-v','ON_ERROR_STOP=1','-d','re8ch_billing'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=log,text=True)
    try:
        p.stdin.write("begin isolation level repeatable read read only;set local timezone='UTC';select pg_export_snapshot();\n");p.stdin.flush();sid=p.stdout.readline().strip()
        if not re.fullmatch(r'[0-9A-Fa-f-]+',sid):raise RuntimeError('backup snapshot failed')
        p.stdin.write('select '+LEGACY_HASH+';\n');p.stdin.flush();fingerprint=p.stdout.readline().strip()
        if not re.fullmatch('[0-9a-f]{64}',fingerprint):raise RuntimeError('backup fingerprint failed')
        p.stdin.write("select json_build_object('balances',(select coalesce(json_agg(json_build_object('id',id,'balance',billing.omni_balance(id)::text) order by id),'[]'::json) from billing.accounts),'sources',(select count(*) from billing.omni_transfer_refs));\n");p.stdin.flush();before=json.loads(p.stdout.readline())
        with (root/'before.json').open('w') as f:json.dump(before,f)
        archive=root/'billing-before.dump'
        with archive.open('wb') as f:
            r=subprocess.run(['sudo','-u','postgres','pg_dump','-Fc','--snapshot='+sid,'re8ch_billing'],stdout=f,stderr=log)
            if r.returncode:raise RuntimeError('private backup failed')
        # Extension-owned balance-maintenance triggers exist before ordinary
        # pg_restore post-data; preserve exact states while restoring stored slots.
        query="""select format('alter table %s %s trigger %I;',t.tgrelid::regclass,
 case t.tgenabled when 'D' then 'disable' when 'R' then 'enable replica' when 'A' then 'enable always' else 'enable' end,t.tgname)
 from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='omni_ledger' and not t.tgisinternal order by 1;\n"""
        p.stdin.write("select coalesce(jsonb_agg(x),'[]'::jsonb) from ("+query.strip().rstrip(';')+") x;\n");p.stdin.flush();states=json.loads(p.stdout.readline())
    finally:
        if p.poll() is None:p.stdin.write('rollback;\n\\q\n');p.stdin.flush();p.wait(timeout=10)
    name='biziops_migrate_222_'+secrets.token_hex(6)
    subprocess.run(['sudo','-u','postgres','createdb','--template=template0',name],check=True,stdout=log,stderr=log)
    (root/'rehearsal.json').write_text(json.dumps({'database':name,'purpose':'billing-migration-backup-restore'}))
    try:
        pg('postgres','alter database '+name+" connection limit 0;comment on database "+name+" is 'biziops-billing-migration-rehearsal';")
        # Root streams the private dump to pg_restore, avoiding granting PostgreSQL
        # filesystem access to the archive or its directory.
        def restore(section):
            with archive.open('rb') as f:
                r=subprocess.run(['sudo','-u','postgres','pg_restore','--exit-on-error','--section='+section,'-d',name],stdin=f,stdout=log,stderr=log)
            if r.returncode:raise RuntimeError('private backup restore failed; inspect operator log')
        restore('pre-data')
        pg(name,"do $$ declare r record;begin for r in select c.oid::regclass obj from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='omni_ledger' and c.relkind='r' loop execute format('alter table %s disable trigger user',r.obj);end loop;end $$;")
        restore('data')
        state_sql='\n'.join(next(iter(row.values())) for row in states)
        pg(name,state_sql)
        restore('post-data')
        after=pg(name,"begin isolation level repeatable read read only;set local timezone='UTC';select "+LEGACY_HASH+';rollback;')
        if after!=fingerprint:raise ValueError('backup restore source fingerprint mismatch')
        balances=json.loads(pg(name,"select json_build_object('balances',(select coalesce(json_agg(json_build_object('id',id,'balance',billing.omni_balance(id)::text) order by id),'[]'::json) from billing.accounts),'sources',(select count(*) from billing.omni_transfer_refs));"))
        if balances!=before:raise ValueError('restored ledger balances differ')
        apply(name,paths)
        os.chown(root,0,grp.getgrnam('postgres').gr_gid);root.chmod(0o710)
        snapshot(name,root/'native-after',paths[0])
        result={'ledger_hash':fingerprint,'archive_sha256':hashlib.sha256(archive.read_bytes()).hexdigest(),'prepared_sql_sha':hashlib.sha256(paths[0].read_bytes()).hexdigest(),'cutover_sql_sha':hashlib.sha256(paths[1].read_bytes()).hexdigest(),'restored_and_reconciled':True,'native_engine_checked':True}
        (root/'verified-backup.json').write_text(json.dumps(result,indent=2)+'\n')
        print(json.dumps({'private_backup_created':True,'restore_balances_match':True,'migration_rehearsed':True,'native_engine_checked':True}))
    finally:
        subprocess.run(['sudo','-u','postgres','dropdb','--force',name],check=True,stdout=log,stderr=log);log.close()


if __name__=='__main__':
    a=argparse.ArgumentParser();a.add_argument('--output',type=Path,required=True);a.add_argument('migrations',type=Path,nargs=2);p=a.parse_args();rehearse(p.output,p.migrations)
