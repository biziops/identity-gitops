"""Disposable PostgreSQL upgrade regression. Run with uv --with pyyaml."""
from pathlib import Path
import json, subprocess, time, uuid
import yaml
BASE=Path(__file__).resolve().parent
ROOT=BASE.parents[2]
name='catalog-audience-'+uuid.uuid4().hex[:10]
def sql(statement):
    result=subprocess.run(['docker','exec','-i',name,'psql','-h','127.0.0.1','-U','postgres','-v','ON_ERROR_STOP=1','-Atq'],input=statement,text=True,capture_output=True)
    if result.returncode: raise RuntimeError(result.stderr)
    return result.stdout.strip()
try:
    subprocess.run(['docker','run','-d','--name',name,'-e','POSTGRES_HOST_AUTH_METHOD=trust','postgres:16'],check=True,capture_output=True)
    for attempt in range(100):
        ready=subprocess.run(['docker','exec',name,'pg_isready','-h','127.0.0.1','-U','postgres'],capture_output=True)
        if ready.returncode==0: break
        time.sleep(.1)
    sql('create role re8ch_billing_owner; create role re8ch_billing_migrator; create role billing_commerce_runtime; grant re8ch_billing_owner to re8ch_billing_migrator; grant billing_commerce_runtime to re8ch_billing_migrator with admin option; alter database postgres owner to re8ch_billing_owner;')
    objects=list(yaml.safe_load_all((ROOT/'clusters/re8ch/billing-runtime-authority-migrations.yaml').read_text()))
    sql(next(x['data']['migration.sql'] for x in objects if x['kind']=='ConfigMap' and x['metadata']['name']=='supabase-billing-dynamic-mcp-catalog-v2'))
    migration=(BASE/'migration.sql').read_text()
    sql(migration);sql(migration)
    f=json.loads((BASE/'fixture.json').read_text());S=f['SERVER'];R=f['REVISION'];U=f['REQUESTOR'];V=f['REVIEWER'];G=f['REGISTRATION']
    sql(f"select * from bifurcate_api.submit_mcp_server_revision('org_one','{U}',{f['submission']})")
    sql(f"select * from bifurcate_api.request_mcp_catalog_registration('{G}','org_one','{S}','{R}','{U}','create-catalog','{f['DIGEST']}','oauthcl_abcdefghijklmnop')")
    for a,b,who in [('requested','validated',U),('validated','approved',V),('approved','published',V)]:
        sql(f"select * from bifurcate_api.transition_mcp_catalog_registration('{G}','{a}','{b}','{who}',null)")
    sql(f"select * from bifurcate_api.activate_mcp_catalog_revision('{G}','{V}')")
    assert sql("select count(*) from bifurcate.active_mcp_catalog where audience_org_ref='org_one'")=='1'
    assert sql("select count(*) from bifurcate.active_mcp_catalog where audience_org_ref='org_other'")=='0'
    sql(f"select * from bifurcate_api.transition_mcp_catalog_registration('{G}','published','revoked','{V}','local regression')")
    assert sql('select count(*) from bifurcate.active_mcp_catalog')=='0'
    sql(migration)
    assert sql("select has_table_privilege('billing_commerce_runtime','bifurcate.mcp_revision_audiences','SELECT')")=='f'
    print('PASS: v2 upgrade, repeat, audience isolation, publication, revocation, bounded privileges')
finally:
    subprocess.run(['docker','rm','-f',name],capture_output=True)
