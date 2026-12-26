"""Price a closed service day from existing VictoriaMetrics series. No debit authority."""
import base64
from collections import defaultdict
from datetime import datetime, timedelta
from decimal import Decimal as D
import json
import subprocess
import sys

# Sample means are normalized over the entire window, including time a pod did not exist.
PROBE = r'''
import json,urllib.request,urllib.parse
base=json.load(open('/etc/birfucate/config.json'))['prometheus']['queryBaseURL']
def read(expr):
    url=base+'/api/v1/query?'+urllib.parse.urlencode({'query':expr,'time':end-1})
    d=json.load(urllib.request.urlopen(url,timeout=80))
    if d.get('isPartial') or d.get('warnings') or not d['data']['result']:
        raise ValueError('incomplete source: '+expr[:45])
    return [[x['metric'],x['value'][1]] for x in d['data']['result']]
def daily(expr):
    return read('sum_over_time(('+expr+')[24h:5m])/288')
out={}
for key,unit in [('cpu','core'),('memory','byte')]:
    out[key+'Capacity']=daily('max by(node)(kube_node_status_allocatable{resource="'+key+'",unit="'+unit+'"})')
by='sum by(node,namespace,pod)'
out['cpu']=daily(by+'(rate(container_cpu_usage_seconds_total{container!="",container!="POD",image!="",pod!=""}[5m]))')
out['memory']=daily(by+'(container_memory_working_set_bytes{container!="",container!="POD",image!="",pod!=""})')
out['network']=read(by+'(increase(container_network_transmit_bytes_total{pod!="",interface="eth0"}[24h]))')
out['pvc']=daily('sum by(exported_namespace)(max by(exported_namespace,persistentvolumeclaim)(kube_persistentvolumeclaim_resource_requests_storage_bytes) and on(exported_namespace,persistentvolumeclaim) kube_persistentvolumeclaim_info{storageclass=~"cephfs.*|rbd.*"})')
out['stored']=daily('max by(pool_id)(ceph_pool_stored) * on(pool_id) group_left(name) max by(pool_id,name)(ceph_pool_metadata)')
print(json.dumps(out))
'''


def value(x):
    n = D(str(x))
    if not n.is_finite() or n < 0:
        raise ValueError('invalid quantity')
    return n


def allocate(nodes, metrics, mapping, hours=24):
    charges = defaultdict(lambda: defaultdict(D))
    missing = defaultdict(set)
    def owner(labels):
        ns = labels['namespace']
        pod = labels.get('pod', '')
        matches = {svc for prefix,svc in mapping.get('pods',{}).get(ns,{}).items() if pod.startswith(prefix)}
        if len(matches)>1:
            raise ValueError('ambiguous service')
        return next(iter(matches),mapping['namespaces'].get(ns,'_shared'))

    catalog = {n['name']:n for n in nodes}
    if len(catalog)!=len(nodes):
        raise ValueError('duplicate node')
    pools = {}
    for name,n in catalog.items():
        if n.get('status')!='confirmed':
            continue
        if n['currency']!='CNY':
            raise ValueError('unmapped currency')
        annual = value(n['annualCost'])
        network = value(n.get('annualConnectivityCost',0))
        hardware = value(n.get('annualHardwareAmortization',annual-network))
        w = n['allocationWeights']
        if hardware+network!=annual or value(w['cpu'])+value(w['ram'])!=1:
            raise ValueError('inconsistent contract')
        pools[name] = dict(cpu=hardware*value(w['cpu'])*hours/8760,memory=hardware*value(w['ram'])*hours/8760,network=network*hours/8760)
    for resource,account in [('cpu','5110'),('memory','5120'),('network','5160')]:
        capacity={l['node']:value(v) for l,v in metrics.get(resource+'Capacity',[])}
        usage=defaultdict(lambda:defaultdict(D))
        for labels,v in metrics[resource]:
            name=labels['node']
            service=owner(labels)
            if name not in pools and value(v):
                missing[service].add('unpriced-node')
            usage[name][service]+=value(v)
        for name,rates in pools.items():
            pool=rates[resource]
            used=sum(usage[name].values(),D(0))
            denom=used if resource=='network' else max(used,capacity.get(name,D(0)))
            if resource!='network' and not capacity.get(name):
                denom=0
            if not denom:
                charges['_shared'][account]+=pool
                continue
            for service,v in usage[name].items():
                charges[service][account]+=pool*v/denom
            charges['_shared'][account]+=pool*(denom-used)/denom
    # Reclassify the shared storage backend. Do not add retail disk prices to a bundled contract.
    storage=sum(charges.pop('_storage',{}).values(),D(0))
    weights=defaultdict(D)
    # RGW consumes the shared backend too. Separate object pools by observed stored bytes.
    used=sum((value(v) for _,v in metrics['stored']),D(0))
    objects=sum((value(v) for l,v in metrics['stored'] if 'rgw' in l.get('name','')),D(0))
    if used and objects:
        share=storage*objects/used
        charges[mapping['bucket']]['5130']+=share
        storage-=share
    for labels,v in metrics['pvc']:
        svc=mapping['namespaces'].get(labels['exported_namespace'],'_shared')
        weights['_shared' if svc=='_storage' else svc]+=value(v)
    total=sum(weights.values(),D(0))
    if not total:
        charges['_shared']['5130']+=storage
    else:
        for service,v in weights.items():
            charges[service]['5130']+=storage*v/total
    if missing.get('_storage'):
        for svc in set(weights)|{mapping['bucket']}:
            missing[svc].add('storage-coverage')
    expected=sum(sum(parts.values()) for parts in pools.values())
    if abs(sum(sum(row.values()) for row in charges.values())-expected)>D('1e-15'):
        raise ValueError('allocation does not conserve cost')
    return dict(basis='contract-v1',pool=str(expected),services={
        k: dict(amounts={a:str(v) for a,v in charges[k].items()},gaps=sorted(missing[k]))
        for k in sorted((set(charges)|set(missing))-{'_storage'})})


def run(day,namespace,catalog_name,mapping,source=None,*,collect_only=False):
    import yaml
    start=datetime.fromisoformat(day)
    if not start.tzinfo or start.hour or start.minute or start.second or start.microsecond:
        raise ValueError('expected local midnight with UTC offset')
    hours=mapping.get('hours',24)
    if type(hours)!=int or not 1<=hours<=24:
        raise ValueError('invalid reporting window')
    end=start+timedelta(hours=hours)
    if end>datetime.now(start.tzinfo):
        raise ValueError('day is still open')
    def kube(*args,stdin=None):
        return json.loads(subprocess.check_output(['k3s','kubectl',*args],text=True,input=stdin))
    catalog=yaml.safe_load(kube('-n',namespace,'get','cm',catalog_name,'-o','json')['data']['node-costs.yaml'])
    if datetime.fromisoformat(catalog['metadata']['effectiveFrom'])>start:
        raise ValueError('catalog not effective')
    metrics=kube('-n','observability-ai','exec','-i','deploy/birfucate-metering','--','python3','-I','-',
                 stdin='end='+str(int(end.timestamp()))+'\n'+PROBE.replace('24h',str(hours)+'h').replace('/288','/'+str(hours*12)))
    report=allocate(catalog['nodes'],metrics,mapping,hours)
    report['hours']=hours
    if not source and not collect_only:
        print(json.dumps(report))
        return
    import hashlib
    report['mapping']=mapping
    report['evidence']=hashlib.sha256(json.dumps([catalog,metrics,mapping],sort_keys=True,default=str).encode()).hexdigest()
    if collect_only:
        return report
    sql="""insert into bifurcate_metering.service_cost_days(source_ref,starts,report)
        values (:'source',:'day',convert_from(decode('%s','base64'),'UTF8')::jsonb);"""%base64.b64encode(json.dumps(report).encode()).decode()
    subprocess.run(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-v','source='+source,
                    '-v','day='+day,'-d','re8ch_billing'],input=sql,text=True,check=True)
