"""Customer-local, single-component subscription. Never imports downloaded code."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from hot import check, require
from release import NS, authorize, canonical, digest

ROOT = Path('/etc/biziops-preferences')
STATE = Path('/var/lib/biziops-preferences')
REPO = 'https://github.com/biziops/identity-gitops.git'
CHANNEL = 'product/preferences/stable.json'
TARGET = 'api.my_preferences(text,uuid,text,text)'


def save(state):
    with tempfile.NamedTemporaryFile(dir=STATE, delete=False) as f:
        f.write(canonical(state))
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, STATE/'state.json')
    fd = os.open(STATE, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def git(*args):
    return subprocess.check_output(['runuser','-u','biziops-feed','--','git','--git-dir=/var/cache/biziops-feed',*args],
                                   timeout=90, stderr=subprocess.DEVNULL)


def sql(config, body):
    return subprocess.check_output(['runuser','-u','postgres','--','psql','-XqAt','-v','ON_ERROR_STOP=1',
                                    '-d',config['database']], input=body.encode(), timeout=30).strip()


def fingerprint(config):
    return digest(sql(config, "select pg_get_functiondef(to_regprocedure('" + TARGET + "'));"))


def install(config, payload):
    if payload is None:
        sql(config, "begin; drop function if exists " + TARGET + "; notify pgrst,'reload schema'; commit;")
        return
    template = (ROOT/'my_preferences.sql').read_bytes()
    require(digest(template) == payload['template'], 'template drift')
    sql(config, template.decode().replace('@CHOICES@',canonical(payload['choices']).decode()))


def grant():
    return json.loads((ROOT/'grant.json').read_text())


def rollback(config, state):
    old = state['accepted']
    install(config, old)
    require(fingerprint(config) == state['fingerprint'], 'restore mismatch')
    if old:
        check(config, old['choices'])
    state['rejected'] = state.pop('pending')
    state['outcome'] = 'restored'
    save(state)
    print('restored prior function and verified baseline', flush=True)


def tick(config, state):
    if 'pending' in state:
        rollback(config,state)
        return
    permission = grant()
    if not permission['enabled'] or permission['expires'] <= time.time():
        return
    head = git('ls-remote',REPO,'refs/heads/main').split()[0].decode()
    if state.get('seen') == head:
        return
    git('fetch','--no-tags','-q','--depth=1',REPO,'refs/heads/main')
    require(git('rev-parse','FETCH_HEAD').decode().strip() == head, 'main moved')
    require(int(git('cat-file','-s',head+':'+CHANNEL)) < 8192, 'oversize')
    bundle = json.loads(git('show',head+':'+CHANNEL))
    payload = bundle['payload']
    with tempfile.NamedTemporaryFile() as sig:
        sig.write(bundle['signature'].encode())
        sig.flush()
        subprocess.run(['ssh-keygen','-Y','verify','-f',str(ROOT/'signers'),'-I','biziops',
                        '-n',NS,'-s',sig.name], input=canonical(payload),check=True,stdout=subprocess.DEVNULL)
    if digest(canonical(payload)) == state.get('last_digest'):
        state['seen'] = head
        save(state)
        return
    authorize(permission,payload,time.time(),state['serial'])
    require(fingerprint(config) == state['fingerprint'], 'unmanaged drift')
    state.update(pending=payload, serial=payload['serial'], last_digest=digest(canonical(payload)), seen=head)
    save(state)
    try:
        install(config,payload)
        check(config,payload['choices'])
        require(grant() == permission and permission['expires'] > time.time(), 'revoked')
        # Customer-only one-shot fault injection after live CRUD, never controlled by a release.
        fault = STATE/'reject-once'
        if fault.exists() and fault.read_text().strip() == str(payload['serial']):
            fault.unlink()
            raise RuntimeError('customer rollback drill after successful live check')
        new_hash = fingerprint(config)
        require(new_hash != digest(b''), 'missing function')
    except BaseException:
        rollback(config,state)
        raise
    state.update(accepted=state.pop('pending'), accepted_head=head, fingerprint=new_hash,
                 outcome='accepted', previous=state['accepted'])
    save(state)
    print('accepted after production CRUD and isolation checks', flush=True)


if __name__ == '__main__':
    os.umask(0o077)
    with (STATE/'lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        config = json.loads((ROOT/'installation.json').read_text())
        path = STATE/'state.json'
        state = json.loads(path.read_text()) if path.exists() else dict(
            serial=0, accepted=None, fingerprint=digest(b''))
        if sys.argv[1:] == ['hot']:
            require('pending' not in state and fingerprint(config) == state['fingerprint'], 'drift')
            check(config,state['accepted']['choices'])
            print('live CRUD, isolation, cleanup passed')
        else:
            tick(config,state)
