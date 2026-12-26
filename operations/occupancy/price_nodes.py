"""Operator cost snapshot. No wallet access. Run locally on the customer's control plane."""
from decimal import Decimal as D
import datetime as dt
import json
import subprocess
import sys
from statistics import median

# Query at one instant through the collector's existing metrics access.
PROBE = """
import json,urllib.parse,urllib.request,time
cfg=json.load(open('/etc/birfucate/config.json'))
base=cfg['prometheus']['queryBaseURL']
ts=int(time.time())
def query(expr):
    url=base+'/api/v1/query?'+urllib.parse.urlencode({'time':ts,'query':expr})
    data=json.load(urllib.request.urlopen(url,timeout=15))
    if data.get('status')!='success' or data.get('isPartial') or data.get('warnings'):
        raise ValueError('partial metric result')
    return data['data']['result']
a=cfg['nodeCostAllocation']
print(json.dumps([ts,a['tenantLabel'],{r['name']:[query(r['capacityQuery']),query(r['usageQuery'])] for r in a['resources']}]))
"""


def number(x):
    v = D(str(x))
    if not v.is_finite() or v < 0:
        raise ValueError('invalid rate or observation')
    return v


def rates(catalog, probe):
    ts, label, resources = probe
    meta = catalog['metadata']
    if catalog['kind'] != 'NodeCostCatalog' or dt.datetime.fromisoformat(meta['effectiveFrom']).timestamp() > ts:
        raise ValueError('inactive cost catalog')
    nodes = {}
    for item in catalog['nodes']:
        name = item['name']
        if name in nodes or item['currency'] != meta['currency']:
            raise ValueError('duplicate node or mixed currency')
        nodes[name] = item
    result = []
    for resource in ('cpu','ram'):
        capacities, usages = resources[resource]
        caps = {}
        used = {}
        for row in capacities:
            node = row['metric']['node']
            if node in caps:
                raise ValueError('ambiguous capacity')
            caps[node] = number(row['value'][1])
        for row in usages:
            node, tenant = row['metric']['node'], row['metric'][label]
            if not tenant or tenant in used.setdefault(node, {}):
                raise ValueError('ambiguous attribution')
            used[node][tenant] = number(row['value'][1])
        for node in sorted(nodes.keys() | caps.keys() | used.keys()):
            n = nodes.get(node,{})
            cap = caps.get(node, D(0))
            usage = used.get(node,{})
            entry = dict(node=node, resource=resource, capacity=cap, consumers=len(usage))
            result.append(entry)
            if n.get('status')!='confirmed':
                entry['status']='pending' if n else 'unlisted'
                continue
            annual = number(n['annualCost'])
            if annual == 0 and n.get('costAllocation','').startswith('included-in-'):
                entry['status']='included'
                continue
            weights = {k:number(v) for k,v in n['allocationWeights'].items()}
            if sum(weights.values())!=1 or weights.get('gpu',0):
                raise ValueError('unsupported allocation weights')
            annual -= number(n.get('annualConnectivityCost', 0))
            if annual < 0 or number(n.get('annualHardwareAmortization', annual)) != annual:
                raise ValueError('inconsistent hardware contract')
            pool = annual * weights[resource] / 8760
            entry.update(pool=pool, status='priced' if cap else 'no_capacity')
            if not cap:
                entry['unattributed']=pool
                continue
            cost = {t:pool*v/max(cap,sum(usage.values())) for t,v in usage.items()}
            entry.update(unit_rate=pool/cap, attributed=cost, unattributed=max(D(0),pool-sum(cost.values())))
        # Internal comparable rates are provisional, never a contracted charge.
        samples = [r['unit_rate'] for r in result if r['resource']==resource and r['status']=='priced']
        if len(samples)>=3:
            for row in result:
                if row['resource']!=resource or row['status'] not in ('pending','unlisted') or not row['capacity']:
                    continue
                rate = median(samples)
                usage = used.get(row['node'],{})
                share = row['capacity']/max(row['capacity'],sum(usage.values()))
                row.update(estimate_basis='median-confirmed-unit-rate', estimate_rate=rate,
                           estimate_pool=rate*row['capacity'],
                           estimate_usage={t:rate*v*share for t,v in usage.items()})
    return dict(as_of=ts,currency=meta['currency'],basis='hourly-run-rate',rows=result)


def main():
    import yaml
    ns, name, *source = sys.argv[1:]
    def kube(*args, stdin=None):
        return json.loads(subprocess.check_output(['k3s','kubectl',*args],input=stdin,text=True))
    catalog=yaml.safe_load(kube('-n',ns,'get','cm',name,'-o','json')['data']['node-costs.yaml'])
    probe=kube('-n','observability-ai','exec','-i','deployment/birfucate-metering','--','python3','-I','-',stdin=PROBE)
    report=json.dumps(rates(catalog,probe),default=str,sort_keys=True)
    if source:
        import base64
        ref, = source
        encoded = base64.b64encode(report.encode()).decode()
        sql = """with snapshot as (select convert_from(decode('%s','base64'),'UTF8')::jsonb doc)
          insert into bifurcate_metering.node_cost_snapshots(source_ref,as_of,report)
          select :'source',to_timestamp((doc->>'as_of')::bigint),doc from snapshot;""" % encoded
        subprocess.run(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-v','source='+ref,
                        '-d','re8ch_billing'],input=sql,text=True,check=True)
    else:
        print(report)


if __name__=='__main__':
    main()
