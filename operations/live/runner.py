"""Operator-only runtime. Public payloads cannot select executables, actors or DBs."""
from contextlib import contextmanager, ExitStack
from pathlib import Path
import argparse
import base64
import fcntl
import hashlib
import json
import os
import resource
import secrets
import subprocess
import sys

from evidence import DATABASE, bootstrap, load, save
from native_fixture import Identity
import session

ROOT = Path(__file__).resolve().parent
STATE = Path('/var/lib/biziops-preferences')
CUSTOMER = Path('/etc/biziops-preferences')
FINANCE = ('billing','bifurcate')


def ensure(value, message):
    if not value:
        raise RuntimeError(message)


def b64(path):
    return base64.b64encode((ROOT/path).read_bytes()).decode()


def scope(service):
    paths = ['live','runner.py','native_fixture.py','evidence.py','traces.json']
    if service == 'identity':
        paths += ['session.py','session-denial.arazzo.yaml','session.arazzo.yaml','session.openapi.yaml']
    else:
        paths += ['ledger.py','ledger_bootstrap.sql','ledger_open.sql','ledger_close.sql',service+'.arazzo.yaml','bifurcate-credit-ledger.json']
    inputs = [ROOT/p for p in paths]+[CUSTOMER/p for p in ['profile.json','live-grant.json']]
    return hashlib.sha256(json.dumps([hashlib.sha256(p.read_bytes()).hexdigest()
                                      for p in inputs]).encode()).hexdigest()


def require_grant(component):
    import time
    g = json.loads((CUSTOMER/'live-grant.json').read_text())
    ensure(g['enabled'] and g['expires'] > time.time() and component in g['services'],
           'customer grant inactive')


@contextmanager
def finance(service, profile, endpoint):
    import ledger
    db = DATABASE[service]
    ledger.recover_books(db)
    with ExitStack() as stack:
        def cleanup(actor):
            flags = actor.cleanup()
            ensure(flags.get('account_deleted') and all(flags.values()), 'actor cleanup failed')
        def user():
            actor = Identity(profile)
            stack.callback(cleanup, actor)
            actor.start()
            return actor
        consumer, provider, foreign = user(), user(), user()
        ensure(len({consumer.user,provider.user,foreign.user}) == 3, 'identities not distinct')
        book = ledger.open_book(db,consumer.user,provider.user)
        try:
            yield dict(Service=service,Endpoint=endpoint,Consumer=consumer.token,
                       Provider=provider.token,Foreign=foreign.token,
                       ConsumerWallet=book['consumer'],ProviderWallet=book['provider'],
                       Unit=book['unit'],Run=secrets.token_hex(16),
                       Arazzo=b64(service+'.arazzo.yaml'),Trace=b64('traces.json'),
                       OpenAPI=b64('bifurcate-credit-ledger.json'))
        finally:
            close = ledger.close_book(db,book)
            ensure(close['zero'] and close['balanced'] and not close['compensated'], 'accounting recovery incomplete')


def execute(service, policy, previous, force, attempt):
    require_grant(service)
    profile = json.loads((CUSTOMER/'profile.json').read_text())
    identity = service == 'identity'
    endpoint = profile['identity_url'] if identity else profile.get('billing_api_url','https://api.re8ch.com/payment')
    guard = session.denial(profile,ROOT) if identity else {'service':service}
    fingerprint = scope(service)
    with subprocess.Popen([ROOT/'live',STATE/'evidence.key'], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as p:
        def send(v):
            p.stdin.write(json.dumps(v).encode()+b'\n')
            p.stdin.flush()
        def receive():
            line = p.stdout.readline()
            ensure(line, 'live check rejected')
            return json.loads(line)
        send(dict(Service=service,Scope=fingerprint,Endpoint=endpoint,Previous=previous,
                  Force=force,LimitMS=policy,Guard=guard))
        plan=receive()
        attempt['plan']=plan
        print(service,plan,flush=True)
        fixture=session.provision(profile, ROOT) if identity else finance(service,profile,endpoint)
        with fixture as data:
            send(data)
            result=receive()
            ensure(result['verified'] is True,'workflow incomplete')
        attempt.update(cleaned=True,elapsed_ms=result['elapsed_ms'])
        require_grant(service)
        ensure(scope(service)==fingerprint, 'runtime drift')
        send({'Cleaned':True})
        receipt=receive()
        ensure(receipt and p.wait(timeout=10)==0,'incomplete evidence')
        return dict(attempt,receipt=receipt,limit_ms=policy,scope=fingerprint)


def promote(service, limit, force):
    state=load(service)
    old=state.get('accepted')
    if state.get('outcome') in ('pending','rejected','recovery_failed'):
        ensure(old,'no previous acceptance, inspect interrupted baseline')
        restore(service,old,state.get('candidate',{}))
        raise RuntimeError('interrupted release restored, retry separately')
    policy=limit or (old['limit_ms'] if old else 300000)
    ensure(0<policy<=600000,'invalid limit')
    attempt={'limit_ms':policy}
    save(service,dict(outcome='pending',accepted=old,candidate=attempt))
    try:
        new=execute(service,policy,old['receipt'] if old else None,force,attempt)
    except BaseException:
        save(service,dict(outcome='rejected' if old else 'failed',accepted=old,candidate=attempt))
        if old:
            restore(service,old,attempt)
        raise
    save(service,dict(outcome='accepted',accepted=new))
    print('accepted',service,flush=True)


def restore(service,old,candidate):
    try:
        fresh=execute(service,old['limit_ms'],None,True,{})
    except BaseException:
        save(service,dict(outcome='recovery_failed',accepted=old,candidate=candidate))
        raise
    save(service,dict(outcome='restored',accepted=fresh,rejected=candidate))
    print('restored',service,flush=True)


if __name__=='__main__':
    os.umask(0o077)
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    ensure(__debug__,'assertions required')
    parser=argparse.ArgumentParser()
    parser.add_argument('service',choices=['identity',*FINANCE])
    parser.add_argument('--limit-ms',type=int)
    parser.add_argument('--force',action='store_true')
    args=parser.parse_args()
    lock='financial' if args.service in FINANCE else 'session'
    with (STATE/(lock+'.lock')).open('w') as f:
        fcntl.flock(f,fcntl.LOCK_EX)
        require_grant(args.service)
        bootstrap(args.service)
        promote(args.service,args.limit_ms,args.force)
