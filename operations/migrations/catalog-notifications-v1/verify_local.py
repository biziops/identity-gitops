"""Run: uv run --with pyyaml --with 'psycopg[binary]' python <this file>."""
from pathlib import Path
import hashlib, json, os, subprocess, time, uuid
import psycopg, yaml
BASE=Path(__file__).resolve().parent
ROOT=BASE.parents[2]
name='catalog-notify-'+uuid.uuid4().hex[:10]
def sql(statement):
    r=subprocess.run(['docker','exec','-i',name,'psql','-h','127.0.0.1','-U','postgres','-v','ON_ERROR_STOP=1','-Atq'],input=statement,text=True,capture_output=True)
    if r.returncode: raise RuntimeError(r.stderr)
    return r.stdout.strip()
try:
    subprocess.run(['docker','run','-d','--name',name,'-p','127.0.0.1::5432','-e','POSTGRES_HOST_AUTH_METHOD=trust','postgres:16'],check=True,capture_output=True)
    for _ in range(100):
        if subprocess.run(['docker','exec',name,'pg_isready','-h','127.0.0.1','-U','postgres'],capture_output=True).returncode==0: break
        time.sleep(.1)
    sql('create role re8ch_billing_owner; create role re8ch_billing_migrator; create role billing_commerce_runtime; grant re8ch_billing_owner to re8ch_billing_migrator; grant billing_commerce_runtime to re8ch_billing_migrator with admin option; alter database postgres owner to re8ch_billing_owner;')
    objects=list(yaml.safe_load_all((ROOT/'clusters/re8ch/billing-runtime-authority-migrations.yaml').read_text()))
    sql(next(x['data']['migration.sql'] for x in objects if x['kind']=='ConfigMap' and x['metadata']['name']=='supabase-billing-dynamic-mcp-catalog-v2'))
    sql((BASE.parent/'catalog-audience-v3/migration.sql').read_text())
    migration=(BASE/'migration.sql').read_text()
    sql(migration);sql(migration)
    if os.getenv("CATALOG_NOTIFICATION_GO_ROOT"):
        sql("create database catalog_e2e template postgres")
    f=json.loads((BASE.parent/'catalog-audience-v3/fixture.json').read_text())
    S,R,U,V,G=[f[k] for k in ['SERVER','REVISION','REQUESTOR','REVIEWER','REGISTRATION']]
    sql(f"select * from bifurcate_api.submit_mcp_server_revision('org_one','{U}',{f['submission']})")
    sql(f"select * from bifurcate_api.request_mcp_catalog_registration('{G}','org_one','{S}','{R}','{U}','create-catalog','{f['DIGEST']}','oauthcl_abcdefghijklmnop')")
    for a,b,who in [('requested','validated',U),('validated','approved',V),('approved','published',V)]:
        sql(f"select * from bifurcate_api.transition_mcp_catalog_registration('{G}','{a}','{b}','{who}',null)")
    port=subprocess.check_output(['docker','port',name,'5432/tcp'],text=True).strip().rsplit(':',1)[1]
    dsn=f'host=127.0.0.1 port={port} user=postgres dbname=postgres'
    with psycopg.connect(dsn,autocommit=True) as one, psycopg.connect(dsn,autocommit=True) as two, psycopg.connect(dsn,autocommit=True) as writer:
        for c in [one,two]: c.execute('LISTEN re8ch_mcp_catalog')
        writer.execute('BEGIN')
        writer.execute(f"select * from bifurcate_api.activate_mcp_catalog_revision('{G}','{V}')")
        assert list(one.notifies(timeout=.05,stop_after=1))==[], 'uncommitted notification escaped'
        writer.execute('COMMIT')
        expected=hashlib.sha256(b'org_one').hexdigest()
        for c in [one,two]:
            signals=list(c.notifies(timeout=1,stop_after=1))
            assert len(signals)==1 and signals[0].payload==expected, 'replica missed commit'
        writer.execute('BEGIN')
        writer.execute(f"update bifurcate.mcp_active_revisions set revision_ref=revision_ref where server_ref='{S}'")
        writer.execute('ROLLBACK')
        assert list(one.notifies(timeout=.05,stop_after=1))==[], 'rollback emitted signal'
        writer.execute(f"select * from bifurcate_api.transition_mcp_catalog_registration('{G}','published','revoked','{V}','local regression')")
        for c in [one,two]:
            signals=list(c.notifies(timeout=1,stop_after=1))
            assert len(signals)==1 and signals[0].payload==expected, 'revoked registration missed invalidation'
    assert sql("select count(*) from bifurcate.active_mcp_catalog")=='0'
    assert sql("select has_table_privilege('billing_commerce_runtime','bifurcate.mcp_revision_audiences','SELECT')")=='f'
    if os.getenv("CATALOG_NOTIFICATION_GO_ROOT"):
        env=dict(os.environ, CATALOG_NOTIFICATION_TEST_DSN=f'postgres://postgres@127.0.0.1:{port}/catalog_e2e?sslmode=disable', CATALOG_NOTIFICATION_TEST_FIXTURE=str(BASE.parent/'catalog-audience-v3/fixture.json'))
        subprocess.run(['go','-C',os.environ['CATALOG_NOTIFICATION_GO_ROOT']+'/platform/apps/tenant-mcp','test','-run','^TestCatalogPostgresCommitToExistingSession$','-v','-count=1','-timeout','60s'],env=env,check=True)
    print('PASS: idempotent migration; commit-only broadcast to two replicas; rollback; registration withdrawal; unchanged privileges')
finally:
    subprocess.run(['docker','rm','-f',name],capture_output=True)
