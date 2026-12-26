"""Signed, allowlisted customer status report shared by the livehook and Pages.

The livehook runs in the customer's cluster, reduces Kubernetes facts to this
allowlist in memory and signs the result with the customer's own Ed25519 key.
biziops only fetches the published envelope and verifies it against the public
key declared in customers.json. Anything outside the allowlist is rejected.
"""
from __future__ import annotations

import base64
import datetime as dt
import hashlib
import json
import re

API_VERSION = 'status.biziops.github.io/v1'
BUCKETS = ((1, '1'), (3, '2-3'), (10, '4-10'), (50, '11-50'), (200, '51-200'))
DISTRIBUTIONS = ('k3s', 'rke2', 'eks', 'gke', 'aks', 'other')
OUTCOMES = ('applied', 'blocked', 'incomplete')
HOUR = '%Y-%m-%dT%H:00Z'


def node_bucket(count: int) -> str:
    for limit, label in BUCKETS:
        if count <= limit:
            return label
    return '201+'


def hour(value: dt.datetime) -> str:
    return value.astimezone(dt.timezone.utc).strftime(HOUR)


def summarize(customer: str, version: dict, nodes: list, states: list[dict | None], now: dt.datetime) -> dict:
    """states: parsed accepted-state.json per declared release, None if absent."""
    git_version = str(version.get('gitVersion', ''))
    match = re.match(r'v?(\d+)\.(\d+)', git_version)
    dist = next((name for name in DISTRIBUTIONS[:-1] if name in git_version), 'other')
    present = [s for s in states if s]
    if len(present) < len(states):
        outcome = 'incomplete'
    elif any(s.get('blocked') for s in present):
        outcome = 'blocked'
    else:
        outcome = 'applied'
    digests = sorted(str(s.get('appliedDigest', '')) for s in present)
    suite = hashlib.sha256('\n'.join(digests).encode()).hexdigest()[:7] if present else 'none'
    applied = max((dt.datetime.fromisoformat(s['updatedAt'].replace('Z', '+00:00')) for s in present), default=None)
    return validate({
        'apiVersion': API_VERSION, 'customer': customer,
        'native': {'outcome': outcome, 'releases': len(present),
                   'appliedHour': hour(applied) if applied else None},
        'version': f'suite+{suite}',
        'kubernetes': {'minor': f'{match[1]}.{match[2]}' if match else 'unknown', 'distribution': dist},
        'scale': {'nodes': node_bucket(len(nodes)) if nodes else '0'},
        'observedHour': hour(now),
    })


def validate(report: dict) -> dict:
    def exact(value, keys, where):
        if not isinstance(value, dict) or set(value) != set(keys):
            raise ValueError(f'{where}: fields differ from allowlist')
    exact(report, {'apiVersion', 'customer', 'native', 'version', 'kubernetes', 'scale', 'observedHour'}, 'report')
    exact(report['native'], {'outcome', 'releases', 'appliedHour'}, 'native')
    exact(report['kubernetes'], {'minor', 'distribution'}, 'kubernetes')
    exact(report['scale'], {'nodes'}, 'scale')
    applied = report['native']['appliedHour']
    checks = [
        report['apiVersion'] == API_VERSION,
        re.fullmatch(r'[a-z0-9][a-z0-9-]{0,62}', str(report['customer'])),
        report['native']['outcome'] in OUTCOMES,
        isinstance(report['native']['releases'], int) and 0 <= report['native']['releases'] <= 64,
        applied is None or re.fullmatch(r'\d{4}-\d{2}-\d{2}T\d{2}:00Z', str(applied)),
        re.fullmatch(r'[0-9A-Za-z.+-]{1,40}', str(report['version'])),
        re.fullmatch(r'\d{1,2}\.\d{1,3}|unknown', str(report['kubernetes']['minor'])),
        report['kubernetes']['distribution'] in DISTRIBUTIONS,
        report['scale']['nodes'] in {'0', '201+'} | {label for _, label in BUCKETS},
        re.fullmatch(r'\d{4}-\d{2}-\d{2}T\d{2}:00Z', str(report['observedHour'])),
    ]
    if not all(checks):
        raise ValueError('report field outside allowlist')
    return report


def sign(report: dict, private_key) -> dict:
    payload = json.dumps(validate(report), sort_keys=True, separators=(',', ':')).encode()
    return {'payload': base64.b64encode(payload).decode(),
            'signature': base64.b64encode(private_key.sign(payload)).decode()}


def verify(envelope: dict, customer: str, public_key_b64: str, now: dt.datetime, max_age_hours: int) -> dict:
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    if not isinstance(envelope, dict) or set(envelope) != {'payload', 'signature'}:
        raise ValueError('envelope fields differ')
    payload = base64.b64decode(envelope['payload'], validate=True)
    Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key_b64)).verify(
        base64.b64decode(envelope['signature'], validate=True), payload)
    report = validate(json.loads(payload))
    if report['customer'] != customer:
        raise ValueError('report belongs to another customer')
    observed = dt.datetime.strptime(report['observedHour'], HOUR).replace(tzinfo=dt.timezone.utc)
    if observed > now + dt.timedelta(hours=1) or now - observed > dt.timedelta(hours=max_age_hours + 1):
        raise ValueError('report is stale or from the future')
    return report


def usage_message(report: dict) -> str:
    k = report['kubernetes']
    dist = '' if k['distribution'] == 'other' else f" {k['distribution']}"
    return f"{report['version']} · k8s {k['minor']}{dist} · {report['scale']['nodes']} nodes"
