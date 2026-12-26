"""Sign an immutable, typed Identity release for the stable channel."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import time

NS = 'biziops.identity.preferences.v1'
SCOPE = 'identity.my_preferences'
CATALOG = {'theme': ['light', 'dark', 'system'], 'locale': ['zh-CN', 'en-US', 'ja-JP']}


CONTRAST = ['high-contrast', *CATALOG['theme']]


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':')).encode()


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def authorize(grant, payload, now, last):
    if not grant['enabled'] or now >= grant['expires']:
        raise ValueError('disabled or expired customer grant')
    if set(payload) != {'issuer','scope','channel','serial','expires','template','choices'}:
        raise ValueError('unknown operation')
    for key in ('issuer','scope','channel','template'):
        if payload[key] != grant[key]:
            raise ValueError('outside delegation: ' + key)
    if payload['scope'] != SCOPE or payload['channel'] != 'stable':
        raise ValueError('wrong target')
    if type(payload['serial']) is not int or not last < payload['serial'] <= 2**53:
        raise ValueError('replay')
    if not now < payload['expires'] <= now + 32 * 86400:
        raise ValueError('expired release or unbounded lease')
    choices = payload['choices']
    catalog = dict(CATALOG)
    if isinstance(choices, dict) and choices.get('theme') == CONTRAST:
        if 'theme.high-contrast' not in grant['features']:
            raise ValueError('contrast not delegated')
        catalog['theme'] = CONTRAST
    if not isinstance(choices, dict) or 'theme' not in choices or any(
            k not in grant['features'] or k not in catalog or v != catalog[k]
            for k,v in choices.items()):
        raise ValueError('unsupported capability')


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('serial', type=int)
    p.add_argument('--signer', required=True)
    p.add_argument('--locale', action='store_true')
    p.add_argument('--contrast', action='store_true')
    args = p.parse_args()
    folder = Path('product/preferences')
    template = (folder/'my_preferences.sql').read_bytes()
    payload = dict(issuer='biziops', scope=SCOPE, channel='stable', serial=args.serial,
                   expires=int(time.time()) + 30 * 86400, template=digest(template),
                   choices=CATALOG if args.locale else {'theme': CATALOG['theme']})
    if args.contrast:
        payload['choices'] = dict(payload['choices'], theme=CONTRAST)
    signature = subprocess.check_output(['ssh-keygen','-Y','sign','-n',NS,'-f',args.signer],
                                        input=canonical(payload)).decode()
    (folder/'stable.json').write_text(json.dumps(dict(payload=payload, signature=signature), indent=2)+'\n')
