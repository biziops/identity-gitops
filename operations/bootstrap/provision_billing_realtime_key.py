"""Provision a dedicated Realtime encryption key only before any tenant exists.

Run on the approved database host. No existing Secret payload is read or changed.
The new credential is streamed into SOPS before Kubernetes receives it.
"""
import argparse
import json
from pathlib import Path
import secrets
import subprocess


def provision(recipient, backup):
    count = subprocess.check_output(['sudo', '-n', '-u', 'postgres', 'psql', '-X',
        '-d', 're8ch_billing', '-Atc', 'SELECT count(*) FROM _realtime.tenants'], text=True).strip()
    if count != '0':
        raise RuntimeError('Realtime tenant data exists; encryption migration requires a separate reviewed procedure')
    existing = subprocess.check_output(['sudo', '-n', 'kubectl', 'get', 'secret',
        'billing-realtime-encryption-v1', '-n', 'supabase-billing', '--ignore-not-found', '-o', 'name'], text=True).strip()
    if existing:
        print('Dedicated credential already provisioned; no rotation performed')
        return
    secret = {'apiVersion': 'v1', 'kind': 'Secret',
        'metadata': {'name': 'billing-realtime-encryption-v1', 'namespace': 'supabase-billing'},
        'type': 'Opaque', 'stringData': {'DB_ENC_KEY': secrets.token_urlsafe(12)}}
    payload = json.dumps(secret).encode()
    encrypted = subprocess.check_output(['sops', '--encrypt', '--age', recipient,
        '--input-type', 'json', '--output-type', 'json', '/dev/stdin'], input=payload)
    path = Path(backup)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with path.open('xb') as stream:
        path.chmod(0o600)
        stream.write(encrypted)
    subprocess.run(['sudo', '-n', 'kubectl', 'create', '-f', '-'], input=payload, check=True, stdout=subprocess.DEVNULL)
    print('Dedicated credential provisioned with encrypted recovery copy; values not returned')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--recipient', required=True)
    parser.add_argument('--backup', required=True)
    args = parser.parse_args()
    provision(args.recipient, args.backup)
