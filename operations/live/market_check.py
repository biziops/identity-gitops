"""Native API access and transaction-only business checks on the customer books."""
import datetime as dt
import fcntl
import json
from pathlib import Path
import uuid

import evidence
import ledger
import runner
from native_fixture import request


def run():
    runner.require_grant('billing')
    profile = json.loads((runner.CUSTOMER/'profile.json').read_text())
    base = (runner.CUSTOMER/'identity-rest.url').read_text().strip()
    with (runner.STATE/'financial.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for name, marker in [('market', 'purchase-subscription-pass'),
                             ('collection', 'resource-write-retry-conflict-occupancy-replay-pass')]:
            sql = Path(__file__).with_name(name+'_check.sql').read_text()
            runner.ensure(sql.strip().endswith('rollback;'), 'transaction boundary missing')
            runner.ensure(evidence.query('billing', sql) == marker, name+' rollback failed')
            component = 'native-'+name+'-rollback'
            evidence.DATABASE[component] = ledger.BILLING
            evidence.save(component, dict(outcome='accepted', check=marker, rolledBack=True))
        statuses = {}
        with runner.finance('billing', profile, base) as c:
            def rpc(op, args=None, denied=None):
                status, data = request('POST', base+'/rpc/'+op, args or {},
                                       {'Authorization': 'Bearer '+c['Consumer']})
                statuses[op] = status
                if denied:
                    runner.ensure(status == 400 and data.get('message') == denied, op+' rejection')
                else:
                    runner.ensure(status == 200, op+' read')
                return data
            rpc('my_tenant_runtime_contexts')
            for op in ('services','subscriptions','usage','earnings'):
                runner.ensure(isinstance(rpc('catalog_'+op).get('items'), list), op+' shape')
            runner.ensure(rpc('catalog_orders') == [], 'unexpected order')
            runner.ensure(rpc('catalog_order', dict(p_order_id=str(uuid.uuid4()))) is None, 'unknown order')
            expires = dt.datetime.now(dt.timezone.utc)+dt.timedelta(minutes=10)
            rpc('catalog_reserve', dict(p_account=c['ProviderWallet'], p_service_ref='hc-market-seller/catalog-test',
                p_scope_hash='a'*64, p_expires=expires.isoformat(), p_idempotency_key=c['Run']), 'wallet access denied')
            rpc('catalog_confirm', dict(p_quote=str(uuid.uuid4())), 'quote access denied')
        evidence.DATABASE['catalog-native-access'] = ledger.BILLING
        evidence.save('catalog-native-access', dict(outcome='accepted', statuses=statuses, cleanup=True))
        print('native access, rollback and cleanup passed')


if __name__ == '__main__':
    run()
