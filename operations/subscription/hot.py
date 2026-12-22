"""The customer owns identity lifecycle. The pinned Go engine owns CRUD and reuse."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import secrets
import subprocess
import time

from native_fixture import Identity, request
from release import canonical, digest

ROOT = Path(__file__).resolve().parent
STATE = Path('/var/lib/biziops-preferences')


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def evidence_key():
    path = STATE/'evidence.key'
    if not path.exists():
        with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), 'wb') as f:
            f.write(secrets.token_bytes(32))
            f.flush()
            os.fsync(f.fileno())
    return path


def scope(config, choices, runtime):
    # The production SQL template uses the typed catalog only for key-local
    # setting membership and key presence. All other SQL bytes must match.
    declaration = b"choices constant jsonb := '" + canonical(choices) + b"';"
    require(runtime.count(declaration) == 1, 'unrecognized SQL catalog')
    normalized = runtime.replace(declaration, b'@CATALOG@')
    files = ['hot.py', 'subscriber.py', 'release.py', 'native_fixture.py', 'grant.json',
             'my_preferences.sql', 'Preferences.lean', 'signers', 'profile.json']
    return digest(canonical([config, sorted(choices), digest(normalized),
                             [digest((ROOT/name).read_bytes()) for name in files]]))


def check(config, choices, runtime, previous=None, force=False, drill=False, inspect_cleanup=None):
    profile = json.loads(Path(config['profile']).read_text())
    url = config['rpc']
    require(url.startswith('https://') and __debug__, 'unsafe fixture')
    req = dict(Endpoint=url, Scope=scope(config, choices, runtime),
               Force=force, Previous=previous, Checks=[])
    for key, options in sorted(choices.items()):
        first, second = options[:2]
        req['Checks'].append(dict(ID='preferences.' + key, Behavior=digest(canonical(options)),
                                  Inputs=dict(preference=key, first=first, second=second)))
    cmd = [ROOT/'hotcheck', ROOT/'preferences.arazzo.yaml', ROOT/'openapi.yaml', evidence_key()]
    with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        def send(obj):
            child.stdin.write(canonical(obj) + b'\n')
            child.stdin.flush()

        def receive():
            line = child.stdout.readline()
            require(line, 'hotcheck rejected workflow')
            return json.loads(line)

        with ExitStack() as stack:
            def cleanup(account):
                flags = account.cleanup()
                require(flags.get('account_deleted') and all(flags.values()), 'account cleanup')

            def ordinary():
                user = Identity(profile)
                stack.callback(cleanup, user)
                user.start()
                return user

            a, b = ordinary(), ordinary()
            require(a.user != b.user, 'subjects')
            headers = {'Authorization':'Bearer ' + a.token, 'apikey':a.anon}
            for attempt in range(10):
                status, actual = request('POST', url, {'action':'capabilities'}, headers)
                if status == 200 and actual == choices:
                    break
                if attempt == 9:
                    raise RuntimeError('capability mismatch')
                time.sleep(1)
            send(dict(req, TokenA=a.token, TokenB=b.token, APIKey=a.anon))
            plan = receive()
            if inspect_cleanup is None:
                print('hotcheck', json.dumps(plan), flush=True)
            else:
                require(force and not plan['Reuse'] and choices and
                        sorted(plan['Run']) == sorted(c['ID'] for c in req['Checks']), 'incomplete live run')
                inspect_cleanup(a.user, b.user)
            if drill:
                # Fail a genuine API assertion from customer policy. No fabricated HTTP errors.
                status, value = request('POST', url, {'action':'capabilities'}, headers)
                require(status == 200 and 'drill-only' in value['theme'],
                        'customer rollback drill: missing canary capability')
        send({'Cleaned': True})
        receipt = receive()
        require(child.wait(timeout=10) == 0 and receipt, 'unconfirmed evidence')
        return {'receipt':receipt, 'plan':plan}
