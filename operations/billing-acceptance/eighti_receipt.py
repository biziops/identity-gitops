"""Deliver one explicitly sponsored receipt with the existing metering collector identity."""
import hashlib
import http.client
import json
from pathlib import Path
import subprocess
import time

# Pin only digests individually approved by the Re8ch payer for this acceptance.
# The digest commits to the subscription, wallet, consuming org and exact operation.
APPROVED = {}
SERVICES = {'8iops/agent-runtime.v1', '8iops/tool-catalog.v1'}


# Absolute UTC expiry in the signed revision, never set by a mounted payload.
EXPIRES = 0
PAYLOAD = Path('/run/approval/receipts.json')
TOKEN = Path('/run/identity/token')


def validate_pair(rows):
    if (len(rows) != 2 or {r['service'] for r in rows} != SERVICES or
            not rows[0]['wallet'] or rows[0]['wallet'] != rows[1]['wallet']):
        raise ValueError('exactly two eligible services for one wallet required')
    for key in ('operation', 'subscription', 'request', 'binding'):
        if not all(r[key] for r in rows) or rows[0][key] == rows[1][key]:
            raise ValueError('distinct authorized reads required')
    for row in rows:
        if (row['payer'] != 're8ch' or row['provider'] != '8iops' or row['tenant'] != '8iops' or
                row['issuer'] != 'https://tools.service.re8ch.com/invocation' or
                row['meter'] != 'successful_calls' or type(row['quantity']) is not int or row['quantity'] != 1):
            raise ValueError('unexpected sponsorship')
    return sorted(rows, key=lambda r: r['service'])


def snapshot():
    """Trusted read authority only. Never print the returned records."""
    raw = subprocess.run([
        'psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-f', str(Path(__file__).with_suffix('.sql'))
    ], check=True, capture_output=True, timeout=10).stdout
    return validate_pair([json.loads(line) for line in raw.splitlines()])


def digest(receipt):
    canonical = json.dumps(receipt, sort_keys=True, separators=(',', ':')).encode()
    return hashlib.sha256(canonical).hexdigest()


def check_window():
    if set(APPROVED) != SERVICES or not 0 < EXPIRES - time.time() <= 900:
        raise ValueError('disabled or outside approved window')


def authorize(rows):
    check_window()
    rows = validate_pair(rows)
    if {r['service']: digest(r) for r in rows} != APPROVED:
        raise ValueError('receipt pair not approved')
    return rows


def _submit(row, collector_token):
    check_window()
    service, proof = row['service'], digest(row)
    if not collector_token or APPROVED.get(service) != proof:
        raise ValueError('missing collector identity or approval')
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
        return service
    finally:
        conn.close()


def deliver_pair():
    check_window()
    rows = authorize(json.loads(PAYLOAD.read_bytes()))
    token = TOKEN.read_text().strip()
    for row in rows:
        _submit(row, token)


if __name__ == '__main__':
    try:
        deliver_pair()
    except Exception:
        raise SystemExit('receipt pair was not fully acknowledged') from None
    print('two usage registrations acknowledged; settlement not requested')
