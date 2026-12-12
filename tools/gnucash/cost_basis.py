"""Exact infrastructure estimates; never authorize a service charge or cash exchange."""
from datetime import datetime
from decimal import Decimal, InvalidOperation
from fractions import Fraction
import hashlib
import json


def instant(value):
    result = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if result.tzinfo is None:
        raise ValueError('timezone required')
    return result


def exact(value):
    if not isinstance(value, str):
        raise ValueError('decimal strings required')
    try:
        number = Decimal(value)
    except InvalidOperation:
        raise ValueError('invalid decimal') from None
    if not number.is_finite() or number < 0:
        raise ValueError('nonnegative finite decimal required')
    return Fraction(number)


def resolve(policy, *, resource, device, region, usage_class, at):
    """Customer device > class > cluster > approved reference; no implicit zero."""
    now = instant(at)
    candidates = []
    for index, rate in enumerate(policy['rates']):
        if rate['resource'] != resource or rate['region'] not in (region, '*'):
            continue
        if rate['usageClass'] != usage_class:
            continue
        if not instant(rate['effectiveFrom']) <= now < instant(rate['expiresAt']):
            continue
        if rate['status'] != 'approved':
            continue
        price = exact(rate['price'])
        if price == 0 and not rate.get('explicitFree', False):
            continue
        scope = rate['scope']
        if rate['source'] == 'customer':
            if scope == 'device' and rate.get('device') == device:
                rank = 0
            elif scope == 'class' and rate.get('deviceClass') == policy['deviceClasses'].get(device):
                rank = 1
            elif scope == 'cluster':
                rank = 2
            else:
                continue
        elif rate['source'] == 'fair-reference' and scope == 'reference':
            if rate.get('deviceClass') != policy['deviceClasses'].get(device):
                continue
            rank = 3
        else:
            continue
        if rate['region'] == '*':
            rank += 0.5
        candidates.append((rank, index, rate))
    if not candidates:
        raise ValueError('cost unavailable: no approved current matching price')
    best = min(x[0] for x in candidates)
    matches = [x[2] for x in candidates if x[0] == best]
    if len(matches) != 1:
        raise ValueError('ambiguous price policy')
    rate = matches[0]
    digest = hashlib.sha256(json.dumps(policy, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
    return {**rate, 'policyRevision': policy['revision'], 'policySha256': digest,
            'estimated': True, 'accountingPosted': False, 'serviceChargeAuthorized': False}


def estimate(policy, *, quantity, quantity_unit, **selection):
    rate = resolve(policy, **selection)
    if quantity_unit != rate['quantityUnit']:
        raise ValueError('quantity unit mismatch')
    amount = exact(quantity) * exact(rate['price'])
    return {'rate': rate, 'quantity': quantity, 'amountNumerator': str(amount.numerator),
            'amountDenominator': str(amount.denominator), 'currency': rate['currency'],
            'quantityUnit': rate['quantityUnit'], 'accountingPosted': False}
