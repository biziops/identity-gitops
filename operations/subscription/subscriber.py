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
import evidence
from release import NS, authorize, canonical, digest

ROOT = Path('/etc/biziops-preferences')
STATE = Path('/var/lib/biziops-preferences')
REPO = 'https://github.com/biziops/identity-gitops.git'
CHANNEL = 'product/preferences/stable.json'
TARGET = 'api.my_preferences(text,uuid,text,text)'


def save(state):
    evidence.save('preferences', dict(state, outcome='pending') if 'pending' in state else state)


def git(*args):
    return subprocess.check_output(['runuser','-u','biziops-feed','--','git','--git-dir=/var/cache/biziops-feed',*args],
                                   timeout=90, stderr=subprocess.DEVNULL)


def sql(config, body):
    return subprocess.check_output(['runuser','-u','postgres','--','psql','-XqAt','-v','ON_ERROR_STOP=1',
                                    '-d',config['database']], input=body.encode(), timeout=30).strip()


def fingerprint(config):
    return digest(sql(config, "select pg_get_functiondef(to_regprocedure('" + TARGET + "'));"))


def context(config):
    # Include policy, privileges, table shape, and the actual function definitions.
    return sql(config, """
        begin isolation level repeatable read read only;
        set local search_path = pg_catalog;
        select nspname,nspowner,nspacl from pg_namespace
          where nspname in ('api','biziops_prefs','auth') order by nspname;
        select pg_get_functiondef('api.my_preferences(text,uuid,text,text)'::regprocedure);
        select pg_get_functiondef(p.oid),p.proacl,p.proowner from pg_proc p where
          p.oid in ('api.current_user_id()'::regprocedure, 'biziops_prefs.active_subject()'::regprocedure)
          order by p.oid;
        select proacl,proowner from pg_proc where oid='api.my_preferences(text,uuid,text,text)'::regprocedure;
        select relacl,relrowsecurity,relforcerowsecurity,relowner from pg_class
          where oid='biziops_prefs.entries'::regclass;
        select * from pg_policies where schemaname='biziops_prefs' order by policyname;
        select attname,atttypid,attnotnull,attacl from pg_attribute
          where attrelid='biziops_prefs.entries'::regclass order by attnum;
        select pg_get_constraintdef(oid) from pg_constraint
          where conrelid='biziops_prefs.entries'::regclass order by oid;
        select pg_get_triggerdef(oid),tgenabled from pg_trigger
          where tgrelid='biziops_prefs.entries'::regclass order by oid;
        select rolname,rolsuper,rolbypassrls,rolinherit from pg_roles
          where rolname in ('authenticated','biziops_preferences_owner','anon') order by rolname;
        select roleid,member,inherit_option,set_option from pg_auth_members order by roleid,member,grantor;
        commit;
    """)


def verify(config, payload, state, force=False, drill=False):
    before = context(config)
    evidence = check(config, payload['choices'], before,
                     state.get('evidence', {}).get('receipt'), force, drill)
    require(before == context(config), 'runtime changed during verification')
    return evidence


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
        state['evidence'] = verify(config, old, state, force=True)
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

        # Customer-only one-shot fault injection after live CRUD, never controlled by a release.
        fault = STATE/'reject-once'
        drill = fault.exists() and fault.read_text().strip() == str(payload['serial'])
        if drill:
            fault.unlink()
        evidence = verify(config, payload, state, drill=drill)
        require(grant() == permission and permission['expires'] > time.time(), 'revoked')
        new_hash = fingerprint(config)
        require(new_hash != digest(b''), 'missing function')
    except BaseException:
        rollback(config,state)
        raise
    state.update(evidence=evidence, accepted=state.pop('pending'), accepted_head=head, fingerprint=new_hash,
                 outcome='accepted', previous=state['accepted'])
    save(state)
    print('accepted after production CRUD and isolation checks', flush=True)


if __name__ == '__main__':
    os.umask(0o077)
    with (STATE/'lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        config = json.loads((ROOT/'installation.json').read_text())
        path = STATE/'state.json'
        evidence.bootstrap('preferences')
        state = evidence.load('preferences')
        if not state and path.exists():
            state = json.loads(path.read_text())
            save(state)
            require(evidence.load('preferences') == state, 'PG migration mismatch')
            path.rename(STATE/'legacy-preferences.json')
        if not state:
            state = dict(serial=0, accepted=None, fingerprint=digest(b''))
        if sys.argv[1:] == ['hot']:
            permission = grant()
            require(permission['enabled'] and permission['expires'] > time.time(), 'disabled grant')
            require('pending' not in state and fingerprint(config) == state['fingerprint'], 'drift')
            state['evidence'] = verify(config, state['accepted'], state, force=True)
            save(state)
            print('live CRUD, isolation, cleanup passed')
        else:
            tick(config,state)
