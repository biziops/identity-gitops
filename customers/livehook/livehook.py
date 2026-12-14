"""biziops livehook: publish a signed, allowlisted status report from inside a
customer cluster. Read-only: /version, list nodes and the declared ssa-state
ConfigMaps via its own ServiceAccount. Raw objects stay in memory; only the
signed summary is served at GET /status.json. No vendor credential, no egress.

Environment: CUSTOMER, RELEASES ("namespace/release,..."), SIGNING_KEY_FILE
(raw 32-byte Ed25519 seed, base64). Port 8080.
"""
from __future__ import annotations

import base64
import datetime as dt
import http.server
import json
import os
import ssl
import threading
import time
import urllib.error
import urllib.request

from report import sign, summarize

SA = '/var/run/secrets/kubernetes.io/serviceaccount/'
API = 'https://kubernetes.default.svc'
CACHE_SECONDS = 600


def kube(path: str):
    request = urllib.request.Request(API + path, headers={'Authorization': 'Bearer ' + open(SA + 'token').read().strip()})
    context = ssl.create_default_context(cafile=SA + 'ca.crt')
    try:
        with urllib.request.urlopen(request, context=context, timeout=15) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def state(namespace: str, release: str):
    cm = kube(f'/api/v1/namespaces/{namespace}/configmaps/ssa-state-{release}')
    raw = (cm or {}).get('data', {}).get('accepted-state.json')
    return json.loads(raw) if raw else None


def collect(customer: str, releases: list[tuple[str, str]], key) -> dict:
    report = summarize(customer, kube('/version'), (kube('/api/v1/nodes') or {}).get('items', []),
                       [state(ns, rel) for ns, rel in releases], dt.datetime.now(dt.timezone.utc))
    return sign(report, key)


def main():
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    key = Ed25519PrivateKey.from_private_bytes(base64.b64decode(open(os.environ['SIGNING_KEY_FILE']).read().strip()))
    customer = os.environ['CUSTOMER']
    releases = [tuple(item.split('/', 1)) for item in os.environ['RELEASES'].split(',') if item]
    cache = {'at': 0.0, 'body': b''}
    lock = threading.Lock()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != '/status.json':
                self.send_error(404)
                return
            with lock:
                if time.time() - cache['at'] > CACHE_SECONDS:
                    try:
                        cache['body'] = json.dumps(collect(customer, releases, key)).encode()
                        cache['at'] = time.time()
                    except Exception:
                        cache['body'], cache['at'] = b'', 0.0
                body = cache['body']
            if not body:
                self.send_error(503)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', 'max-age=600')
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass  # never log requests or raw data

    http.server.ThreadingHTTPServer(('', 8080), Handler).serve_forever()


if __name__ == '__main__':
    main()
