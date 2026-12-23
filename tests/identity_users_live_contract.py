#!/usr/bin/env python3
"""Disposable GoTrue + PostgreSQL + PostgREST + real gateway CRUD contract.
Requires Docker, Go and Schemathesis 4.29.0. Never accepts a production URL.
"""
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[1]
SECRET = 're8ch-disposable-contract-secret-at-least-32-characters'
PREFIX = 're8ch-users-' + uuid.uuid4().hex[:10]
containers = []
process = None


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def jwt(claims):
    enc = lambda obj: base64.urlsafe_b64encode(json.dumps(obj).encode()).decode().rstrip('=')
    data = enc({'alg': 'HS256', 'typ': 'JWT'}) + '.' + enc({'exp': int(time.time()) + 3600, **claims})
    signature = base64.urlsafe_b64encode(hmac.new(SECRET.encode(), data.encode(), hashlib.sha256).digest()).decode().rstrip('=')
    return data + '.' + signature


def upstream(repository):
    images = (ROOT / 'postgres/upstream.images').read_text().splitlines()
    image, = [i for i in images if i.startswith('docker.io/' + repository + ':')]
    if not re.fullmatch(r'docker\.io/[a-z0-9/.-]+:[\w.-]+@sha256:[0-9a-f]{64}', image):
        raise ValueError('Publisher digest required')
    if repository == "library/postgres":
        return image.replace("docker.io/", "public.ecr.aws/docker/", 1)
    return image


def docker(name, image, port=None, env=None):
    name = PREFIX + '-' + name
    args = ['docker', 'run', '-d', '--name', name, '--network', PREFIX]
    if port:
        args += ['-p', f'127.0.0.1::{port}']
    for key, value in (env or {}).items():
        args += ['-e', f'{key}={value}']
    if image.startswith('public.ecr.aws/docker/library/postgres:') and image == upstream('library/postgres'):
        try:
            run(*args, image, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        except subprocess.CalledProcessError as error:
            message = error.stderr or ''
            print(message, file=sys.stderr)
            if error.returncode != 125 or not re.search(
                r'(?i)\b(?:toomanyrequests|too many requests|(?:status(?: code)?[: ]+|http/2 )429)\b', message
            ):
                raise
            # Keep the original tag and publisher digest. Never retry startup
            # failures or fall back to a mutable image.
            mirror = image.replace('public.ecr.aws/docker/', 'mirror.gcr.io/', 1)
            run(*args, mirror, stdout=subprocess.DEVNULL)
    else:
        run(*args, image, stdout=subprocess.DEVNULL)
    containers.append(name)
    if port:
        binding = run('docker', 'port', name, str(port), capture_output=True).stdout.strip()
        return 'http://' + binding


def sql(source):
    run('docker', 'exec', '-i', PREFIX + '-pg', 'psql', '-U', 'postgres', '-v', 'ON_ERROR_STOP=1', input=source, stdout=subprocess.DEVNULL)


def wait(url):
    for _ in range(90):
        try:
            with urllib.request.urlopen(url, timeout=2):
                return
        except (urllib.error.URLError, OSError):
            time.sleep(1)
    raise RuntimeError('Disposable service did not start: ' + url)


def request(url, method='GET', body=None, token=None, expected=200):
    headers = {'Content-Type': 'application/json'}
    if token:
        headers['Authorization'] = 'Bearer ' + token
    req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), method=method, headers=headers)
    try:
        response = urllib.request.urlopen(req, timeout=10)
    except urllib.error.HTTPError as error:
        response = error
    data = json.loads(response.read())
    assert response.status == expected, (method, url, response.status, data)
    return data


def start_auth():
    run('docker', 'network', 'create', PREFIX, stdout=subprocess.DEVNULL)
    docker('pg', upstream('library/postgres'), env={'POSTGRES_PASSWORD': 'test-only'})
    # Docker initdb briefly starts a socket-only server, then restarts it.
    # TCP readiness waits for the final server, avoiding a CI startup race.
    for _ in range(60):
        if subprocess.run(['docker', 'exec', PREFIX + '-pg', 'pg_isready', '-h', '127.0.0.1', '-U', 'postgres'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            break
        time.sleep(1)
    else:
        raise RuntimeError("Disposable PostgreSQL did not become ready")
    sql("""create role anon; create role authenticated; create role service_role;
      create role supabase_admin; create role supabase_auth_admin login password 'test-only';
      create role authenticator noinherit login password 'test-only';
      grant anon,authenticated,service_role to authenticator;
      create schema auth authorization supabase_auth_admin;
      alter role supabase_auth_admin set search_path=auth,public;
      grant create on database postgres to supabase_auth_admin;
      create extension if not exists pgcrypto;""")
    auth = docker('auth', upstream('supabase/gotrue'), 9999, {
        'GOTRUE_API_HOST': '0.0.0.0', 'GOTRUE_API_PORT': '9999', 'PORT': '9999', 'API_EXTERNAL_URL': 'http://localhost:9999',
        'GOTRUE_SITE_URL': 'http://localhost:9999', 'GOTRUE_DB_DRIVER': 'postgres',
        'GOTRUE_DB_DATABASE_URL': f'postgres://supabase_auth_admin:test-only@{PREFIX}-pg:5432/postgres?sslmode=disable',
        'GOTRUE_JWT_SECRET': SECRET, 'GOTRUE_JWT_ADMIN_ROLES': 'service_role',
        'GOTRUE_JWT_DEFAULT_GROUP': 'authenticated', 'GOTRUE_JWT_AUD': 'authenticated', 'GOTRUE_EXTERNAL_EMAIL_ENABLED': 'true',
        'GOTRUE_RATE_LIMIT_EMAIL_SENT': '10000',
    })
    wait(auth + '/health')
    return auth


def main():
    global process
    auth = start_auth()
    key = jwt({'role': 'service_role'})
    admin = request(auth + '/admin/users', 'POST', {'email': 'harry@re8ch.com', 'password': 'Disposable-admin-only-42!', 'email_confirm': True, 'role': 'authenticated'}, key)
    migrations = ['025_supabase_identity_core', '026_identity_unified_org_authority',
      '028_identity_admin_directory_hierarchy', '029_identity_org_tree_management',
      '030_identity_personal_roots', '031_identity_profile_devices', '032_identity_devices_rpc',
      '033_identity_directory_profile', '034_identity_avatar_source', '035_identity_email_hook_authority',
      '036_identity_avatar_upload', '037_identity_avatar_jobs', '038_identity_passkey_session_fallback',
      '039_identity_child_org_inherited_management', '046_identity_platform_sessions_auth',
      '046_identity_platform_sessions', '047_identity_platform_organizations', '048_identity_platform_users_auth', '048_identity_platform_users',
      '051_identity_active_organization', '070_identity_agent_session_bootstrap_auth', '070_identity_agent_session_bootstrap', '071_identity_agent_one_time_session_auth', '071_identity_agent_one_time_session']
    for migration in migrations:
        sql((ROOT / 'sql' / (migration + '.sql')).read_text())
    ordinary = request(auth + '/admin/users', 'POST', {'email': 'ordinary@example.com', 'password': 'Disposable-member-only-42!', 'email_confirm': True, 'role': 'authenticated'}, key)
    sql(f"insert into core.organization_members(tenant_ref,user_id,role,status) values('admin','{uuid.UUID(admin['id'])}','owner','active') on conflict (tenant_ref,user_id) do update set role='owner',status='active';")
    token = request(auth + '/token?grant_type=password', 'POST', {'email': 'harry@re8ch.com', 'password': 'Disposable-admin-only-42!'})['access_token']
    member = request(auth + '/token?grant_type=password', 'POST', {'email': 'ordinary@example.com', 'password': 'Disposable-member-only-42!'})['access_token']
    rest = docker('rest', upstream('postgrest/postgrest'), 3000, {
      'PGRST_DB_URI': f'postgres://authenticator:test-only@{PREFIX}-pg:5432/postgres',
      'PGRST_DB_SCHEMAS': 'api', 'PGRST_DB_ANON_ROLE': 'anon', 'PGRST_JWT_SECRET': SECRET})
    wait(rest + '/')
    admin_contexts = request(rest + '/rpc/my_tenant_runtime_contexts', 'POST', {}, token)
    assert sum(1 for context in admin_contexts if context['is_active']) == 1
    assert request(rest + '/rpc/select_active_organization', 'POST', {'p_tenant_ref': 'admin'}, token)['tenantRef'] == 'admin'
    admin_contexts = request(rest + '/rpc/my_tenant_runtime_contexts', 'POST', {}, token)
    assert [context['tenant_ref'] for context in admin_contexts if context['is_active']] == ['admin']
    ordinary_contexts = request(rest + '/rpc/my_tenant_runtime_contexts', 'POST', {}, member)
    assert len(ordinary_contexts) == 1 and ordinary_contexts[0]['tenant_kind'] == 'personal' and ordinary_contexts[0]['is_active']
    request(rest + '/rpc/select_active_organization', 'POST', {'p_tenant_ref': 'admin'}, member, 403)
    request(rest + '/rpc/platform_session_entitlement', 'POST', {}, token)
    request(rest + '/rpc/platform_session_entitlement', 'POST', {}, member)
    with tempfile.TemporaryDirectory(prefix=PREFIX) as tmp:
        binary = str(Path(tmp) / 'gateway')
        run('go', 'build', '-tags', 'server', '-o', binary, './functions/re8ch-auth-gateway', cwd=ROOT)
        # Kernel-selected local port, then start the real HTTP gateway.
        import socket
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0)); port = listener.getsockname()[1]
        gateway = f'http://127.0.0.1:{port}'
        env = {'PATH': os.environ.get('PATH', ''), 'PORT': str(port),
          'IDENTITY_AUTH_URL': auth, 'IDENTITY_USER_URL': auth + '/user', 'IDENTITY_RW_URL': rest,
          'PLATFORM_ORG_DEPENDENCIES_URL': '',
          'IDENTITY_RO_URL': rest, 'IDENTITY_GOTRUE_SERVICE_ROLE_KEY': key}
        process = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wait(gateway + '/healthz')
        path = gateway + '/v2/users'
        for caller, expected in [(None, 401), ('invalid', 401), (member, 403)]:
            for method, suffix, body in [('GET', '', None), ('POST', '', {'email': 'denied@example.com'}), ('GET', '/' + ordinary['id'], None), ('PATCH', '/' + ordinary['id'], {'displayName': 'Denied'}), ('DELETE', '/' + ordinary['id'], None)]:
                request(path + suffix, method, body, caller, expected)
        created = request(path, 'POST', {'email': 'crud@example.com', 'displayName': 'Created'}, token, 201)
        item = path + '/' + created['id']
        assert created['emailConfirmed'] is False
        assert request(item, token=token)['displayName'] == 'Created'
        assert request(item, 'PATCH', {'displayName': 'Updated'}, token)['displayName'] == 'Updated'
        # No dependency authority configured => fail closed for a real personal org.
        request(item, 'DELETE', token=token, expected=503)
        # Resource-free fixture: remove the personal root in this disposable DB only.
        uid = str(uuid.UUID(created['id']))
        sql(f"delete from core.organization_members where tenant_ref in(select tenant_ref from core.organizations where personal_owner_id='{uid}'); delete from core.organizations where personal_owner_id='{uid}';")
        request(item, 'DELETE', token=token)
        request(item, token=token, expected=404)
        request(item, 'PATCH', {'displayName': 'Gone'}, token, 404)
        request(item, 'DELETE', token=token, expected=404)
        request(path + '/' + admin['id'], 'DELETE', token=token, expected=409)
        # Every generated created user has a personal root; use a loopback-only
        # dependency stub, while all identity/session/profile operations stay real.
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        import threading
        class Dependencies(BaseHTTPRequestHandler):
            def do_GET(self):
                data = json.dumps({'tenantRef': self.path.rsplit('/', 1)[-1], 'canArchive': True}).encode()
                self.send_response(200); self.send_header('Content-Type', 'application/json'); self.end_headers(); self.wfile.write(data)
            def log_message(self, *args): pass
        dependencies = ThreadingHTTPServer(('127.0.0.1', 0), Dependencies)
        threading.Thread(target=dependencies.serve_forever, daemon=True).start()
        process.terminate(); process.wait(timeout=10)
        env['PLATFORM_ORG_DEPENDENCIES_URL'] = f'http://127.0.0.1:{dependencies.server_port}'
        process = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wait(gateway + '/healthz')
        st = os.environ.get('SCHEMATHESIS_BIN') or shutil.which('schemathesis')
        assert st, 'Install schemathesis==4.29.0'
        result = subprocess.run([st, 'run', str(ROOT / 'openapi/identity-users.yaml'), '--url', gateway,
            '--header', 'Authorization: Bearer ' + token, '--checks', 'all', '--no-shrink', '--max-examples', '100', '--max-time', '120', '--max-failures', '1', '--workers', '1'], cwd=tmp, env={**os.environ, 'SCHEMATHESIS_HOOKS': 'identity_users_hooks', 'PYTHONPATH': str(ROOT / 'tests')})
        if result.returncode: raise RuntimeError('Schemathesis failed; see sanitized report above')
        # A logged-out session cannot reuse its stored platform entitlement.
        req = urllib.request.Request(auth + '/logout', method='POST', headers={'Authorization': 'Bearer ' + token})
        urllib.request.urlopen(req).close()
        request(path, token=token, expected=401)
        dependencies.shutdown()
        print('Live GoTrue/PostgREST CRUD, auth isolation, revocation and Schemathesis passed.')


if __name__ == '__main__':
    try:
        main()
    finally:
        if process:
            process.terminate(); process.wait(timeout=10)
        for name in reversed(containers):
            subprocess.run(['docker', 'rm', '-f', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(['docker', 'network', 'rm', PREFIX], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
