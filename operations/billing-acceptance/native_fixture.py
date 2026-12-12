"""Operator-only isolated PostgreSQL/OmniLedger + native HTTP acceptance fixture.

No production rows are copied. Customer passwords and session/signing material
stay in process memory. The configured IdP issues real ordinary-user sessions.
The fixture database must have the explicit disposable prefix and purpose tag.
"""
import argparse
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import pwd
import resource
import secrets
import signal
import socket
import socketserver
import subprocess
import time
import threading
import urllib.error
import urllib.request
import uuid


def request(method, url, body=None, headers=None):
    h = {'Accept': 'application/json', **(headers or {})}
    if body is not None:
        h['Content-Type'] = 'application/json'
    r = urllib.request.Request(url, method=method, headers=h,
        data=None if body is None else json.dumps(body).encode())
    try:
        response = urllib.request.urlopen(r, timeout=30)
    except urllib.error.HTTPError as error:
        response = error
    raw = response.read()
    try:
        value = json.loads(raw)
    except ValueError:
        value = {'non_json': True}
    return response.status, value


def redact(value, protected=()):
    if isinstance(value, dict):
        return {k: '[redacted]' if any(s in k.lower() for s in ('token','password','secret','cookie','apikey'))
                else redact(v, protected) for k,v in value.items()}
    if isinstance(value, list):
        return [redact(v, protected) for v in value]
    if isinstance(value, str):
        for item in protected:
            if item:
                value = value.replace(item, '[redacted]')
        if 'Bearer ' in value or 'eyJ' in value:
            return '[redacted credential]'
    return value


def binding(ref):
    namespace, name, key = ref.split('/')
    obj = json.loads(subprocess.check_output(['kubectl','get','secret',name,'-n',namespace,'-o','json']))
    return base64.b64decode(obj['data'][key]).decode()


class Identity:
    def __init__(self, profile):
        self.url = profile['identity_url'].rstrip('/')
        if not self.url.startswith('https://'):
            raise ValueError('native IdP must use verified HTTPS')
        self.admin = binding(profile['identity_admin_ref'])
        self.anon = binding(profile['identity_anon_ref'])
        self.email = 'biziops-222-' + uuid.uuid4().hex + '@example.invalid'
        self.password = secrets.token_urlsafe(32)
        self.user = self.token = self.refresh = None

    def start(self):
        status, user = request('POST', self.url+'/admin/users',
            {'email':self.email,'password':self.password,'email_confirm':True},
            {'Authorization':'Bearer '+self.admin,'apikey':self.admin})
        assert status in (200,201), 'native account creation failed'
        self.user = user['id']
        status, session = request('POST', self.url+'/token?grant_type=password',
            {'email':self.email,'password':self.password},{'apikey':self.anon})
        assert status == 200, 'native password grant failed'
        self.token, self.refresh = session['access_token'], session['refresh_token']
        claims = json.loads(base64.urlsafe_b64decode(self.token.split('.')[1]+'==='))
        assert claims['sub'] == self.user and claims['role'] == 'authenticated'
        status, user = request('GET',self.url+'/user',headers={'Authorization':'Bearer '+self.token,'apikey':self.anon})
        assert status == 200 and user['id'] == self.user

    def cleanup(self):
        result = {}
        try:
            if self.token:
                status,_ = request('POST',self.url+'/logout?scope=global',headers={'Authorization':'Bearer '+self.token,'apikey':self.anon})
                result['logout'] = status == 204
                status,_ = request('POST',self.url+'/token?grant_type=refresh_token',{'refresh_token':self.refresh},{'apikey':self.anon})
                result['refresh_revoked'] = status in (400,401)
        finally:
            if self.user:
                status,_ = request('DELETE',self.url+'/admin/users/'+self.user,{'should_soft_delete':True},
                    {'Authorization':'Bearer '+self.admin,'apikey':self.admin})
                result['account_deleted'] = status in (200,204)
        return result


def port():
    with socket.socket() as s:
        s.bind(('127.0.0.1',0))
        return s.getsockname()[1]


def service_jwt(secret, role):
    encode = lambda value: base64.urlsafe_b64encode(json.dumps(value,separators=(',',':')).encode()).decode().rstrip('=')
    body = encode({'alg':'HS256','typ':'JWT'})+'.'+encode({'role':role,'exp':int(time.time())+300})
    return body+'.'+base64.urlsafe_b64encode(hmac.new(secret.encode(),body.encode(),hashlib.sha256).digest()).decode().rstrip('=')


class Fixture:
    def __init__(self, root, profile):
        self.root, self.profile = root, profile
        metadata = json.loads((root/'fixture.json').read_text())
        self.database = metadata['database']
        assert metadata['purpose'] == 'native-billing-222' and self.database.startswith('biziops_accept_222_')
        assert self.database.replace('_','').isalnum()
        self.secret = secrets.token_urlsafe(48)
        self.collector_secret = secrets.token_urlsafe(48)
        self.identities = {}
        self.children = []
        self.pgrst_port, self.api_port = port(),port()

    def sql(self, sql, variables=None):
        argv = ['sudo','-u','postgres','psql','-XAt','-v','ON_ERROR_STOP=1','-d',self.database]
        for key,value in (variables or {}).items():
            argv += ['-v',key+'='+str(value)]
        result = subprocess.run(argv,input=sql,text=True,capture_output=True)
        if result.returncode:
            raise RuntimeError('fixture SQL failed: '+result.stderr[-500:])
        return result.stdout.strip()

    def start(self):
        pg = pwd.getpwnam('postgres')
        os.chown(self.root,0,pg.pw_gid)
        self.root.chmod(0o710)
        for name in ('postgrest',):
            (self.root/name).chmod(0o755)
        env = dict(os.environ,PGRST_DB_URI='postgresql://postgres@/'+self.database+'?host=/var/run/postgresql',
            PGRST_DB_SCHEMAS='payment_api',PGRST_DB_ANON_ROLE='anon',PGRST_JWT_SECRET=self.secret,
            PGRST_SERVER_HOST='127.0.0.1',PGRST_SERVER_PORT=str(self.pgrst_port),
            PGOPTIONS='-c default_transaction_isolation=serializable')
        log = (self.root/'postgrest.log').open('a')
        self.children.append(subprocess.Popen([str(self.root/'postgrest')],env=env,stdout=log,stderr=log,
            user=pg.pw_uid,group=pg.pw_gid))
        env = dict(os.environ,RE8CH_AUTH_BASE_URL=self.profile['gateway_url'],
            BILLING_POSTGREST_RW_BASE_URL='http://127.0.0.1:'+str(self.pgrst_port),
            BILLING_POSTGREST_RO_BASE_URL='http://127.0.0.1:'+str(self.pgrst_port),
            BILLING_PGRST_JWT_SECRET=self.secret,BILLING_CREDITS_ENABLED="true",BILLING_USAGE_TOKEN=self.collector_secret,PAYMENT_LISTEN_ADDR='127.0.0.1:'+str(self.api_port))
        log = (self.root/'billing-api.log').open('a')
        self.children.append(subprocess.Popen([str(self.root/'billing-api')],env=env,stdout=log,stderr=log))
        for _ in range(100):
            try:
                if request('GET','http://127.0.0.1:'+str(self.api_port)+'/healthz')[0]==200 and request('GET','http://127.0.0.1:'+str(self.pgrst_port)+'/')[0] in (200,401):
                    break
            except OSError:
                pass
            if any(child.poll() is not None for child in self.children):
                raise RuntimeError('isolated API process exited during startup')
            time.sleep(.1)
        else:
            raise RuntimeError('isolated API startup timed out')
        for name in ('consumer','provider','foreign'):
            identity = Identity(self.profile)
            self.identities[name] = identity
            identity.start()
        return {'ordinary_native_accounts':3,'database_isolated':True,'production_rows_copied':False,
                'external_cash_transacted':False,'ready':True}

    def command(self, command):
        action = command['action']
        if action == 'request':
            path = command['path']
            assert path.startswith(('/v1/credit-ledger/','/v1/bifurcate/','/v1/internal/bifurcate/','/v1/credits/'))
            identity = self.identities[command.get('actor','consumer')]
            headers = {'Authorization':'Bearer '+identity.token}
            if command.get('key'):
                headers['Idempotency-Key'] = command['key']
            status,body = request(command.get('method','GET'),'http://127.0.0.1:'+str(self.api_port)+path,
                command.get('body'),headers)
            return {'http':status,'body':body}
        if action == 'observe':
            status,body=request('POST','http://127.0.0.1:'+str(self.api_port)+'/v1/internal/bifurcate/resource-observations',
                command['body'],{'Authorization':'Bearer '+self.collector_secret})
            return {'http':status,'body':body}
        if action == 'register_unit':
            # Isolated service authority only; never an ordinary user's token.
            status,body = request('POST','http://127.0.0.1:'+str(self.pgrst_port)+'/rpc/credit_unit_register',
                {'p_unit':command['unit'],'p_minor_scale':command.get('minor_scale',0)},
                {'Authorization':'Bearer '+service_jwt(self.secret,'service_role'),'Content-Profile':'payment_api'})
            return {'http':status,'body':body}
        if action == 'genesis':
            wallet,unit,amount = str(command['wallet']),str(command['unit']),int(command['amount'])
            uuid.UUID(wallet)
            assert unit.startswith('ACCEPT_') and unit.replace('_','').isalnum() and 0<amount<=9223372036854775807
            # Genesis is fixture setup, not a provider payment acceptance claim.
            sql="""begin isolation level serializable;
              insert into billing.accounts(owner_kind,owner_ref,unit) values('system','issuance',:'unit') on conflict do nothing;
              select billing.omni_post('purchase','fixture-genesis:'||:'wallet',
               (select id from billing.accounts where owner_kind='system' and owner_ref='issuance' and unit=:'unit'),:'wallet'::uuid,:'amount'::bigint);
              commit;"""
            self.sql(sql,{'wallet':wallet,'unit':unit,'amount':amount})
            return {'fixture_genesis':True,'external_cash':False}
        if action == 'stats':
            sql="""select json_build_object('units',(select count(*) from billing.credit_units),
              'measurements',(select count(*) from bifurcate_metering.measurements),'transfers',(select count(*) from billing.omni_transfer_refs),
              'open_quotas',(select count(*) from bifurcate_metering.quotas where state='active'))"""
            return json.loads(self.sql(sql))
        raise ValueError('unsupported fixture command')

    def cleanup(self):
        result = {}
        for name,identity in self.identities.items():
            try:
                result[name] = identity.cleanup()
            except Exception:
                result[name] = {'cleanup_failed':True}
        for child in reversed(self.children):
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    child.kill();child.wait()
        result['api_processes_stopped'] = all(p.poll() is not None for p in self.children)
        return result


def serve(root,profile):
    os.umask(0o077)
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    path = root/'native.sock'
    if path.exists():
        raise RuntimeError('an isolated fixture already owns this socket')
    fixture = Fixture(root,profile)
    def terminate(*args):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM,terminate)
    signal.signal(signal.SIGALRM,terminate)
    signal.alarm(1800)
    server = None
    try:
        ready = fixture.start()
        (root/'native-ready.json').write_text(json.dumps(ready))
        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                command = json.loads(self.rfile.readline(1<<20))
                if command.get('action')=='stop':
                    self.wfile.write(b'{"stopping":true}\n')
                    threading.Thread(target=self.server.shutdown,daemon=True).start()
                    return
                try:
                    value = fixture.command(command)
                except Exception as error:
                    value = {'fixture_error':str(error)}
                protected = [fixture.secret,fixture.collector_secret]+[item for identity in fixture.identities.values()
                    for item in (identity.admin,identity.anon,identity.password,identity.token,identity.refresh) if item]
                safe = redact(value,protected)
                with (root/'native-receipts.jsonl').open('a') as log:
                    log.write(json.dumps(safe)+'\n')
                self.wfile.write((json.dumps(safe)+'\n').encode())
        server = socketserver.ThreadingUnixStreamServer(str(path),Handler)
        path.chmod(0o600)
        server.serve_forever()
    finally:
        if server:
            server.server_close()
            path.unlink(missing_ok=True)
        (root/'native-cleanup.json').write_text(json.dumps(fixture.cleanup()))


def send(root):
    commands = json.load(__import__('sys').stdin)
    if not isinstance(commands,list):
        commands = [commands]
    for command in commands:
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as client:
            client.connect(str(root/'native.sock'))
            client.sendall((json.dumps(command)+'\n').encode())
            print(client.makefile().readline().strip(),flush=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--root',type=Path,required=True)
    parser.add_argument('--profile',type=Path)
    parser.add_argument('--send',action='store_true')
    args=parser.parse_args()
    if args.send:
        send(args.root)
    else:
        if not args.profile:
            parser.error('--profile required for operator startup')
        serve(args.root,json.loads(args.profile.read_text()))
