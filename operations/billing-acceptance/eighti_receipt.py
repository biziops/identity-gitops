"""Deliver one explicitly sponsored receipt with the existing metering collector identity."""
import hashlib
import http.client
import json
from pathlib import Path
import subprocess

# Pin only digests individually approved by the Re8ch payer for this acceptance.
# The digest commits to the subscription, wallet, consuming org and exact operation.
APPROVED = {}
SERVICES = {'8iops/agent-runtime.v1', '8iops/tool-catalog.v1'}


def snapshot(operation, subscription):
    raw = subprocess.run([
        'psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-v', 'operation=' + operation,
        '-v', 'subscription=' + subscription, '-f', str(Path(__file__).with_suffix('.sql'))
    ], check=True, capture_output=True, timeout=10).stdout
    if len(raw.splitlines()) != 1:
        raise ValueError('expected one eligible operation and active subscription')
    return json.loads(raw)


def digest(receipt):
    canonical = json.dumps(receipt, sort_keys=True, separators=(',', ':')).encode()
    return hashlib.sha256(canonical).hexdigest()


def deliver(operation, subscription, collector_token):
    row = snapshot(operation, subscription)
    service = row['service']
    proof = digest(row)
    if (service not in SERVICES or APPROVED.get(service) != proof or
            row['payer'] != 're8ch' or row['provider'] != '8iops' or row['tenant'] != '8iops' or
            row['operation'] != operation or row['subscription'] != subscription or
            row['meter'] != 'successful_calls' or row['quantity'] != 1 or not collector_token):
        raise ValueError('exact Re8ch sponsorship required')
    # Fixed acceptance slots deliberately conflict on any different receipt.
    event = dict(event_id='re8ch:8i-read-acceptance-v1:' + service,
                 service_ref=service, wallet_id=row['wallet'], meter_code=row['meter'],
                 quantity='1', period_start=row['start'], period_end=row['end'],
                 evidence_sha256=proof, source_kind='platform_gateway')
    conn = http.client.HTTPSConnection('api.re8ch.com', timeout=10)
    try:
        conn.request('POST', '/payment/v1/internal/credits/usage-events', json.dumps(event),
                     {'Authorization': 'Bearer ' + collector_token, 'Content-Type': 'application/json'})
        response = conn.getresponse()
        if response.status != 202:
            raise RuntimeError('usage registration failed')
        result = json.loads(response.read(65536))
        if (result.get('event_id') != event['event_id'] or result.get('service_ref') != service or
                result.get('account_id') != row['wallet'] or result.get('evidence_sha256') != proof):
            raise RuntimeError('usage acknowledgement mismatch')
        return result
    finally:
        conn.close()
