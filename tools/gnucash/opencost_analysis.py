"""Private, read-only allocation analysis. Cost estimates never post accounting."""
import argparse
from decimal import Decimal
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
from cost_basis import resolve, exact, instant

METERS={'cpu':('cpuCoreHours','core-hour',1),'ram':('ramByteHours','GiB-hour',1073741824),
        'gpu':('gpuHours','GPU-hour',1),'storage':('pvByteHours','GiB-hour',1073741824)}


def analyze(payload,policy,region):
    if int(payload.get('code',0))!=200 or not isinstance(payload.get('data'),list):
        raise ValueError('OpenCost allocation response required')
    rows=[]
    for allocation_set in payload['data']:
        if not isinstance(allocation_set,dict):raise ValueError('invalid allocation set')
        for key,a in allocation_set.items():
            node=(a.get('properties') or {}).get('node')
            if not node:
                rows.append({'allocation':key,'state':'unavailable','reason':'explicit node identity required'});continue
            start,end=instant(a['start']),instant(a['end'])
            if end<=start:raise ValueError('invalid allocation window')
            for resource,(field,unit,divisor) in METERS.items():
                if field not in a:continue
                if isinstance(a[field],float):raise ValueError('parse OpenCost numbers as decimal strings')
                q=exact(str(a[field]))/divisor
                row={'allocation':key,'node':node,'resource':resource,'start':a['start'],'end':a['end'],
                     'quantityNumerator':str(q.numerator),'quantityDenominator':str(q.denominator),'quantityUnit':unit}
                if q==0:
                    rows.append({**row,'state':'no-allocation'});continue
                try:
                    if any(start<instant(r[k])<end for r in policy['rates'] if r['resource']==resource for k in ['effectiveFrom','expiresAt']):
                        raise ValueError('split allocation at price-version boundary')
                    rate=resolve(policy,resource=resource,device=node,region=region,usage_class='on-demand',at=a['start'])
                    if unit!=rate['quantityUnit']:raise ValueError('quantity unit mismatch')
                    cost=q*exact(rate['price'])
                    rows.append({**row,'state':'estimated','currency':rate['currency'],'amountNumerator':str(cost.numerator),
                                 'amountDenominator':str(cost.denominator),'rate':rate})
                except ValueError as e:
                    rows.append({**row,'state':'unavailable','reason':str(e)})
    return {'schema':'biziops.opencost-cost-analysis/v1','demoOnly':policy['demoOnly'],'policyRevision':policy['revision'],
            'accountingPosted':False,'cashExchanged':False,'rows':rows,
            'missingPriceIsZero':False,'sellingPricesModified':False}


if __name__=='__main__':
    os.umask(0o077)
    p=argparse.ArgumentParser();p.add_argument('--allocation',type=Path,required=True);p.add_argument('--policy',type=Path,required=True);p.add_argument('--region',required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
    raw=a.allocation.read_bytes();payload=json.loads(raw,parse_float=str);policy=json.loads(a.policy.read_text())
    result=analyze(payload,policy,a.region);result['inputSha256']=hashlib.sha256(raw).hexdigest()
    a.output.write_text(json.dumps(result,indent=2)+'\n');a.output.chmod(0o600)
    print(json.dumps({'analysis_written':True,'accounting_posted':False,'raw_payload_published':False}))
