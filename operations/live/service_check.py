"""Execute as an operator alongside the installed runner. No credentials on disk or stdout."""
import datetime as dt
import fcntl
import hashlib
import json
import urllib.error
import urllib.request

import runner


def exercise(ctx):
    def call(actor, path, payload=None, status=200, key=None):
        headers = {'Authorization': 'Bearer '+ctx[actor], 'Content-Type': 'application/json'}
        if key:
            headers['Idempotency-Key'] = key
        req = urllib.request.Request(ctx['Endpoint'].rstrip('/')+'/v1/bifurcate/'+path,
            data=None if payload is None else json.dumps(payload).encode(), headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=30) as response:
                runner.ensure(response.status == status, 'unexpected response status')
                return json.load(response)
        except urllib.error.HTTPError as exc:
            runner.ensure(exc.code == status, f'{path.split("/")[0]} got {exc.code}, expected {status}')

    run = ctx['Run']
    price = dict(owner_account=ctx['ProviderWallet'], name='calculator-'+run, revision='1',
                 meter='app.calculation', measurement_unit='calculation',
                 bundle_quantity='1', price_atoms='100', public=True)
    model = call('Provider','models',price,201)
    mid = model['id']
    runner.ensure(call('Provider','models',price,201)['id']==mid,'tariff duplicated')
    call('Provider','models',dict(price,price_atoms='101'),409)
    call('Provider','models',dict(price,meter='catalog.calculation',revision='2'),403)
    path = 'models/'+mid
    offer = call('Consumer',path)
    runner.ensure('observations' not in offer,'customer saw merchant data')
    now = dt.datetime.now(dt.timezone.utc)
    start = (now-dt.timedelta(seconds=30)).isoformat()
    body = dict(model=mid, wallet=ctx['ConsumerWallet'], resource_ref=offer['quota_resource'],
                capacity='2', starts=start, ends=(now+dt.timedelta(minutes=5)).isoformat(),
                allow_provider=True, budget_atoms='100')
    call('Consumer','quotas',dict(body,resource_ref='wrong-service'),400,run+'-bad')
    quota = call('Consumer','quotas',body,201,run+'-sub')['id']
    event = dict(quota=quota, event_id=run+'-operation', quantity='1', start=start,
                 end=now.isoformat(), evidence_sha256=hashlib.sha256((run+':2+3=5').encode()).hexdigest())
    call('Foreign','measurements',event,403)
    item = call('Provider','measurements',event,201)
    runner.ensure(item['charge_atoms']=='100','unexpected tariff')
    call('Provider','measurements',dict(event,event_id=run+'-overflow'),409)
    settlement = 'measurements/'+item['id']+'/settle'
    call('Provider',settlement,{})
    retry = call('Provider','measurements',event,201)
    runner.ensure(retry['id']==item['id'],'duplicate operation')
    call('Provider',settlement,{})
    obs = call('Provider',path)['observations']
    runner.ensure(obs['settled_atoms']=='100' and obs['measurements']=='1','incorrect service metrics')
    call('Provider','measurements/'+item['id']+'/refunds',{'amount':'100'},201,run+'-refund')
    call('Consumer','quotas/'+quota+'/close',{})
    obs = call('Provider',path)['observations']
    runner.ensure(obs['refunded_atoms']=='100' and obs['provider_net_atoms']=='0','refund not reflected')
    runner.ensure(call('Consumer','quotas/'+quota+'/reconciliation')['balanced'],'quota unbalanced')


def main():
    with (runner.STATE/'financial.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        runner.require_grant('bifurcate')
        profile=json.loads((runner.CUSTOMER/'profile.json').read_text())
        endpoint=profile.get('billing_api_url','https://api.re8ch.com/payment')
        with runner.finance('bifurcate',profile,endpoint) as ctx:
            exercise(ctx)
    print('accepted: calculator registration, subscription, settlement, replay, denial, budget, refund, reconciliation')


if __name__ == '__main__':
    main()
