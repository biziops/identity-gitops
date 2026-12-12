"""Only account lifecycle uses the local operator. All business calls are ordinary HTTPS."""
from contextlib import ExitStack
import json
from pathlib import Path
import time

from native_fixture import Identity, request


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def check(config, choices):
    profile = json.loads(Path(config['profile']).read_text())
    url = config['rpc']
    require(url.startswith('https://') and __debug__, 'unsafe fixture')
    with ExitStack() as stack:
        def cleanup(account):
            flags = account.cleanup()
            require(flags.get('account_deleted') and all(flags.values()), 'account cleanup')

        def ordinary():
            user = Identity(profile)
            stack.callback(cleanup, user)
            user.start()
            return user

        def call(actor, action, status=200, **body):
            headers = {'Authorization': 'Bearer ' + actor.token, 'apikey': actor.anon}
            code, obj = request('POST', url, dict(body, action=action), headers)
            require(code == status, action + ' HTTP ' + str(code))
            return obj

        a, b = ordinary(), ordinary()
        require(a.user != b.user, 'subjects')
        for attempt in range(10):
            try:
                require(call(a, 'capabilities') == choices, 'capability mismatch')
                break
            except RuntimeError:
                if attempt == 9:
                    raise
                time.sleep(1)
        for key, (first, second, *_) in choices.items():
            item = call(a, 'create', preference=key, setting=first)
            ref = {'entry_id': item['id']}
            require(item == dict(id=item['id'], preference=key, setting=first), 'create')
            call(a, 'create', 409, preference=key, setting=first)
            require(call(a, 'read', **ref) == item and call(a, 'list') == [item], 'read')
            require(call(b, 'list') == [], 'cross list')
            call(b, 'read', 404, **ref)
            call(b, 'update', 404, setting=second, **ref)
            call(b, 'delete', 404, **ref)
            call(a, 'update', 400, setting='invalid', **ref)
            require(call(a, 'read', **ref) == item, 'unauthorized mutation')
            updated = dict(item, setting=second)
            require(call(a, 'update', setting=second, **ref) == updated, 'update')
            require(call(a, 'read', **ref) == updated, 'persisted')
            call(a, 'delete', **ref)
            call(a, 'read', 404, **ref)
            require(call(a, 'list') == [], 'cleanup')
