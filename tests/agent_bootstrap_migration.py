#!/usr/bin/env python3
"""Exercise bootstrap CAS against disposable local PostgreSQL; never production."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PG = Path(os.environ.get('RE8CH_TEST_POSTGRES_BIN', '/opt/homebrew/opt/postgresql@15/bin'))
with tempfile.TemporaryDirectory(prefix='re8ch-agent-bootstrap-') as directory:
    work = Path(directory)
    def run(command, **kwargs):
        result = subprocess.run(command, text=True, capture_output=True, **kwargs)
        if result.returncode:
            raise RuntimeError(result.stderr)
        return result
    run([str(PG / 'initdb'), '-D', str(work / 'db'), '-A', 'trust', '-U', 'postgres'])
    run([str(PG / 'pg_ctl'), '-D', str(work / 'db'), '-l', str(work / 'server.log'), '-o', f'-k {work} -h "" -p 5432', 'start'])
    def sql(source):
        return run([str(PG / 'psql'), '-h', str(work), '-U', 'postgres', '-p', '5432', '-v', 'ON_ERROR_STOP=1', '-At'], input=source)
    try:
        sql('''
create role supabase_admin; create role supabase_auth_admin;
create role authenticated;create role anon;create role service_role;
create schema auth authorization supabase_auth_admin;
create schema core authorization supabase_admin;create schema api authorization supabase_admin;
grant usage on schema auth to supabase_admin;
grant usage on schema api to authenticated;
set role supabase_auth_admin;
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,deleted_at timestamptz,encrypted_password text,last_sign_in_at timestamptz);
create table auth.sessions(id uuid primary key,user_id uuid);
create table auth.refresh_tokens(user_id text);
alter table auth.users enable row level security;alter table auth.sessions enable row level security;
grant select,references on auth.users to supabase_admin;
create policy rpc_user_read on auth.users for select to supabase_admin using(true);
reset role;set role supabase_admin;
create table core.organization_members(user_id uuid,tenant_ref text,status text);
create function api.current_user_id() returns uuid language sql stable as $$ select current_setting('test.actor')::uuid $$;
create function core.has_platform_session(uuid) returns boolean language sql stable as $$ select current_setting('test.admin')::boolean $$;
reset role;
''')
        sql('set role supabase_auth_admin;\n' + (ROOT / 'sql/070_identity_agent_session_bootstrap_auth.sql').read_text())
        sql('set role supabase_admin;\n' + (ROOT / 'sql/070_identity_agent_session_bootstrap.sql').read_text())
        sql('set role supabase_auth_admin;\n' + (ROOT / 'sql/071_identity_agent_one_time_session_auth.sql').read_text())
        sql('set role supabase_admin;\n' + (ROOT / 'sql/071_identity_agent_one_time_session.sql').read_text())
        sql('set role supabase_admin;\n' + (ROOT / 'sql/072_identity_agent_session_renew.sql').read_text())
        source = (ROOT / 'sql/tests/070_identity_agent_session_bootstrap.sql').read_text()
        sql(source)
        sql((ROOT / 'sql/tests/071_identity_agent_one_time_session.sql').read_text())
        sql((ROOT / 'sql/tests/072_identity_agent_session_renew.sql').read_text())
        print('bootstrap/renewal migration CAS/RLS/first-login/replay/terminal tests passed')
    finally:
        run([str(PG / 'pg_ctl'), '-D', str(work / 'db'), '-m', 'immediate', 'stop'])
