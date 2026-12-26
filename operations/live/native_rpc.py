"""Direct PostgREST checks. Run with the customer fixture and financial lock."""
import datetime as dt
import fcntl
import hashlib
import json
from pathlib import Path
from urllib.parse import urlsplit

import evidence
import runner
from native_fixture import request


def check(ctx, base):
    require = runner.ensure
    consumer, provider, foreign = 'Consumer', 'Provider', 'Foreign'
    require(ctx['Unit'] == 'HOTCHECK', 'unexpected book')
    seen = set()

    def rpc(who, name, denied=False, error=None, **args):
        status, row = request('POST', base + '/rpc/' + name, args,
                              {'Authorization': 'Bearer ' + ctx[who]})
        code = row.get('code') if isinstance(row, dict) else None
        if error:
            require((status, code) == error, f'{name} expected {error}, got {status} {code}')
        elif denied:
            require(status == 403 and code == '42501', f'{name} expected denial, got {status} {code}')
        else:
            require(status == 200, f'{name} failed {status} {code}')
            seen.add(name)
        return row

    buyer, seller = ctx['ConsumerWallet'], ctx['ProviderWallet']
    def balance(amount):
        wallets = rpc(consumer, 'my_wallets')
        require(any(w['wallet_id'] == buyer and w['available_atoms'] == str(amount)
                    for w in wallets), 'unexpected balance')
    balance(10000)
    require(all(w['wallet_id'] != buyer for w in rpc(foreign, 'my_wallets')), 'wallet leak')
    rpc(foreign, 'my_journal', denied=True, wallet_id=buyer)
    now = dt.datetime.now(dt.timezone.utc)
    def when(seconds):
        return (now + dt.timedelta(seconds=seconds)).isoformat()
    run = ctx['Run']
    model = rpc(provider, 'bifurcate_model_register', p_owner_account=seller,
                p_name='Hotcheck', p_revision=run, p_meter='app.meter', p_measurement_unit='call',
                p_bundle_quantity=1, p_price_atoms=2, p_public=False)['id']
    require(rpc(provider, 'bifurcate_model_read', p_model=model)['id'] == model, 'model')
    rpc(foreign, 'bifurcate_model_read', denied=True, p_model=model)
    tariff = dict(p_owner_account=seller, p_name='calculator-' + run, p_revision='1',
                  p_meter='app.calculation', p_measurement_unit='call',
                  p_bundle_quantity=1, p_price_atoms=2, p_public=True)
    register = 'bifurcate_model_register'
    model = rpc(provider, register, **tariff)['id']
    require(rpc(provider, register, **tariff)['id'] == model, 'tariff duplicate')
    rpc(provider, register, error=(409,'23505'), **dict(tariff, p_price_atoms=3))
    rpc(provider, register, denied=True, **dict(tariff, p_revision='2', p_meter='catalog.calculation'))
    offer = rpc(consumer, 'bifurcate_model_read', p_model=model)
    require('observations' not in offer and offer['quota_resource'] == 'app:' + model, 'offer')
    subscription = dict(p_model=model, p_wallet=buyer, p_resource_ref=offer['quota_resource'],
                        p_capacity=4, p_starts=when(-3600), p_ends=when(3600),
                        p_allow_provider=True, p_budget_atoms=8, p_key=run)
    rpc(consumer, 'bifurcate_quota_create', error=(400,'22023'),
        **dict(subscription, p_resource_ref='wrong-service', p_key=run+'bad'))
    quota = rpc(consumer, 'bifurcate_quota_create', **subscription)['id']
    require(rpc(consumer, 'bifurcate_quota_create', **subscription)['id'] == quota, 'duplicate reserve')
    balance(9992)
    rpc(foreign, 'bifurcate_quota_read', denied=True, p_quota=quota)
    require(rpc(consumer, 'bifurcate_quota_read', p_quota=quota)['id'] == quota, 'quota')
    args = dict(p_quota=quota, p_event_id=run, p_quantity=2, p_start=when(-60), p_end=when(0),
                p_evidence_sha256=hashlib.sha256(run.encode()).hexdigest())
    rpc(foreign, 'bifurcate_measurement_record', denied=True, **args)
    mid = rpc(provider, 'bifurcate_measurement_record', **args)['id']
    require(rpc(provider, 'bifurcate_measurement_record', **args)['id'] == mid, 'replay')
    rpc(provider, 'bifurcate_measurement_record', error=(400,'P0001'),
        **dict(args, p_event_id=run+'overflow', p_quantity=3))
    for _ in range(2):
        settled = rpc(provider, 'bifurcate_measurement_settle', p_measurement=mid)
        require(settled['state'] == 'settled' and settled['charge_atoms'] == 4, 'charge')
    def observations():
        return rpc(provider, 'bifurcate_model_read', p_model=model)['observations']
    totals = observations()
    require(totals['settled_atoms'] == '4' and totals['measurements'] == '1', 'usage')
    refund = dict(p_measurement=mid, p_amount=1, p_key=run)
    rpc(consumer, 'bifurcate_measurement_refund', denied=True, **refund)
    for _ in range(2):
        rpc(provider, 'bifurcate_measurement_refund', **refund)
    require(observations()['refunded_atoms'] == '1', 'duplicate refund')
    rpc(provider, 'bifurcate_measurement_refund', **dict(refund, p_amount=3, p_key=run+'final'))
    totals = observations()
    require(totals['refunded_atoms'] == '4' and totals['provider_net_atoms'] == '0', 'net')
    rpc(consumer, 'bifurcate_quota_close', p_quota=quota)
    require(rpc(consumer, 'bifurcate_quota_reconcile', p_quota=quota)['balanced'] is True, 'book')
    balance(10000)
    require(int(rpc(consumer, 'my_journal', wallet_id=buyer)['count']) > 0, 'journal')
    require(len(seen) == 11, 'incomplete coverage')
    return sorted(seen)


def main(base):
    parts = urlsplit(base)
    runner.ensure(parts.scheme == 'https' and parts.hostname and not parts.username
                  and parts.path.endswith('/rest/v1') and not parts.query and not parts.fragment,
                  'expected customer PostgREST base')
    profile = json.loads((runner.CUSTOMER / 'profile.json').read_text())
    with (runner.STATE / 'financial.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for component in ('billing', 'bifurcate'):
            runner.require_grant(component)
        evidence.DATABASE['native_rpc'] = evidence.DATABASE['billing']
        evidence.bootstrap('native_rpc')
        doc = {'outcome':'pending', 'reuse':[], 'sha256':hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}
        evidence.save('native_rpc', doc)
        try:
            with runner.finance('bifurcate', profile, base) as ctx:
                doc['rpc'] = check(ctx, base)
            for component in ('billing', 'bifurcate'):
                runner.require_grant(component)
        except BaseException:
            evidence.save('native_rpc', dict(doc, outcome='failed'))
            raise
        evidence.save('native_rpc', dict(doc, outcome='accepted', cleaned=True))
        print('accepted 11 native RPCs, denials, replay, balanced cleanup')


if __name__ == '__main__':
    main((runner.CUSTOMER / 'identity-rest.url').read_text().strip())
