"""Run the rendered installation with the restricted production role shape."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import yaml

root = Path(__file__).resolve().parents[3]
product = Path(sys.argv[1]).resolve() / 'runtime/8i/migrations'
cm = next(yaml.safe_load_all((root/'clusters/re8ch/eighti-install.yaml').read_text()))
with tempfile.TemporaryDirectory(dir='/tmp') as tmp:
    env = dict(LANG='en_US.UTF-8', PATH=os.environ['PATH'], PGHOST=tmp, PGDATABASE='re8ch_billing', PGUSER='postgres',
               INSTALL_ORGANIZATION='example', INSTALL_INSTALLATION='agent-runtime',
               INSTALL_ACCOUNTUID='00000000-0000-4000-8000-000000000000', INSTALL_ISSUER='https://issuer.example')
    def run(*args, **kw):
        return subprocess.run(args, env=env, check=True, text=True, **kw)
    data = tmp + '/data'
    run('initdb','-D',data,'-U','postgres','-A','trust',stdout=subprocess.DEVNULL)
    run('pg_ctl','-D',data,'-o',f"-k {tmp} -c listen_addresses='' ",'-l',tmp+'/pg.log','start')
    try:
        run('createdb',env['PGDATABASE'])
        psql = ('psql','-X','-v','ON_ERROR_STOP=1')
        run(*psql,input="""
CREATE ROLE eighti_owner;
CREATE ROLE mcp_catalog_runtime;
CREATE ROLE supabase_admin LOGIN NOSUPERUSER NOINHERIT CREATEROLE;
CREATE ROLE eighti_migrator;
GRANT eighti_owner TO supabase_admin WITH ADMIN TRUE, INHERIT FALSE, SET FALSE;
SET ROLE supabase_admin;
GRANT eighti_owner TO eighti_migrator WITH ADMIN FALSE, INHERIT FALSE, SET TRUE GRANTED BY CURRENT_USER;
RESET ROLE;
CREATE SCHEMA eighti AUTHORIZATION eighti_owner;
SET ROLE eighti_owner;
""" + (product/'003_catalog.sql').read_text() + '\n' + (product/'004_meta.sql').read_text())
        installer = (*psql,'-U','supabase_admin')
        for _ in range(2):
            run(*installer,input=cm['data']['migration.sql'])
            assert run(*installer,'-Atc',"""SELECT rolsuper, has_schema_privilege('eighti','USAGE'),
                pg_has_role('eighti_owner','SET') FROM pg_roles WHERE rolname=current_user""",
                       capture_output=True).stdout.strip() == 'f|f|f'
        env['INSTALL_ACCOUNTUID'] = '00000000-0000-4000-8000-000000000001'
        try:
            run(*installer,input=cm['data']['migration.sql'],capture_output=True)
        except subprocess.CalledProcessError as error:
            assert 'conflicting or inactive installation' in error.stderr
        else:
            raise AssertionError('changed UID was accepted')
    finally:
        run('pg_ctl','-D',data,'stop')
