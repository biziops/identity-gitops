"""biziops livehook: publish a signed, allowlisted status report from inside a
customer cluster. Reads /version, lists nodes and gets the declared ssa-state
ConfigMaps via its own ServiceAccount. Raw objects stay in memory; only the
signed summary is served. No vendor credential, no egress, no request logging.

The signing key is created inside the cluster on first start and kept in the
Secret `livehook-signing-key` of the livehook's own namespace; the private seed
never leaves the cluster. GET /public-key returns the public half so the
customer can pin it in biziops customers.json.

Environment: CUSTOMER, RELEASES ("namespace/release,..."). Port 8080.
Stdlib only, so it runs on a stock pinned Python image.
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

from ed25519 import SigningKey
from report import sign, summarize

SA = '/var/run/secrets/kubernetes.io/serviceaccount/'
KEY_SECRET = 'livehook-signing-key'
CACHE_SECONDS = 600


def api_base() -> str:
    host = os.environ.get('KUBERNETES_SERVICE_HOST', 'kubernetes.default.svc')
    port = os.environ.get('KUBERNETES_SERVICE_PORT', '443')
    return f'https://[{host}]:{port}' if ':' in host else f'https://{host}:{port}'


def kube(path: str, body: dict | None = None):
    request = urllib.request.Request(
        api_base() + path, method='POST' if body is not None else 'GET',
        data=json.dumps(body).encode() if body is not None else None,
        headers={'Authorization': 'Bearer ' + open(SA + 'token').read().strip(),
                 'Content-Type': 'application/json'})
    context = ssl.create_default_context(cafile=SA + 'ca.crt')
    try:
        with urllib.request.urlopen(request, context=context, timeout=15) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if error.code == 404 and body is None:
            return None
        raise


def signing_key(namespace: str) -> SigningKey:
    path = f'/api/v1/namespaces/{namespace}/secrets'
    for _ in range(3):
        secret = kube(f'{path}/{KEY_SECRET}')
        if secret is not None:
            return SigningKey(base64.b64decode(secret['data']['seed']))
        try:
            kube(path, {'apiVersion': 'v1', 'kind': 'Secret', 'type': 'Opaque',
                        'metadata': {'name': KEY_SECRET, 'namespace': namespace},
                        'data': {'seed': base64.b64encode(os.urandom(32)).decode()}})
        except urllib.error.HTTPError as error:
            if error.code != 409:  # another replica created it first
                raise
    raise RuntimeError('signing key secret unavailable')


def state(namespace: str, release: str):
    cm = kube(f'/api/v1/namespaces/{namespace}/configmaps/ssa-state-{release}')
    raw = (cm or {}).get('data', {}).get('accepted-state.json')
    return json.loads(raw) if raw else None


def collect(customer: str, releases: list[tuple[str, str]], key) -> dict:
    report = summarize(customer, kube('/version'), (kube('/api/v1/nodes') or {}).get('items', []),
                       [state(ns, rel) for ns, rel in releases], dt.datetime.now(dt.timezone.utc))
    return sign(report, key)


def main():
    namespace = open(SA + 'namespace').read().strip()
    key = signing_key(namespace)
    public_key = (json.dumps({'algorithm': 'Ed25519',
                              'publicKey': base64.b64encode(key.public_bytes).decode()}) + '\n').encode()
    customer = os.environ['CUSTOMER']
    releases = [tuple(item.split('/', 1)) for item in os.environ['RELEASES'].split(',') if item]
    cache = {'at': 0.0, 'body': b''}
    lock = threading.Lock()

    class Handler(http.server.BaseHTTPRequestHandler):
        def reply(self, body: bytes, max_age: int):
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', f'max-age={max_age}')
            self.send_header('Access-Control-Allow-Origin', '*')
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == '/healthz':
                self.reply(b'{"ok":true}\n', 0)
                return
            if self.path == '/public-key':
                self.reply(public_key, 3600)
                return
            if self.path != '/status.json':
                self.send_error(404)
                return
            with lock:
                if time.time() - cache['at'] > CACHE_SECONDS:
                    try:
                        cache['body'] = (json.dumps(collect(customer, releases, key)) + '\n').encode()
                        cache['at'] = time.time()
                    except Exception:
                        cache['body'], cache['at'] = b'', 0.0
                body = cache['body']
            if not body:
                self.send_error(503)
                return
            self.reply(body, CACHE_SECONDS)

        def log_message(self, *args):
            pass  # never log requests or raw data

    http.server.ThreadingHTTPServer(('', 8080), Handler).serve_forever()


if __name__ == '__main__':
    main()
