"""Reconcile current namespace ownership and read-only OpenCost evidence."""
import json
import math
import re
import subprocess
import time
import uuid


def kube(path):
    return json.loads(subprocess.check_output(
        ['kubectl','--request-timeout=18s','get','--raw',path],timeout=22))


PERSONAL = re.compile('personal-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}')


def ready(row):
    status = row.get('status',{})
    return (not row['metadata'].get('deletionTimestamp')
            and status.get('observedGeneration') == row['metadata']['generation']
            and any(x['type']=='Ready' and x['status']=='True' for x in status.get('conditions',[])))


def personal(tenants, claims, active):
    """Namespaces of personal organizations that share a runtime, as {name: (organization, uid, runtime uid)}.

    Such an organization has no Tenant of its own, so managedNamespaces never names its namespaces.
    The controller records each of them in a TenantNamespace, including the UID it created.
    """
    own = {row['metadata']['name'] for row in tenants}
    runtime = next((row['metadata']['uid'] for row in tenants if row['metadata']['name']=='personal-standard'
                    and row['spec'].get('lifecycle')=='Active' and ready(row)), None)
    found = {}
    for row in claims:
        spec = row['spec']
        org, name = spec['tenantRef'], spec['namespaceName']
        if (not runtime or org in own or org not in active or not PERSONAL.fullmatch(org)
            or spec.get('operation') != 'EnsurePresent' or not ready(row)):
            continue
        entry = (org, row['status'].get('namespaceUID'), runtime)
        found[name] = entry if found.get(name,entry)==entry else None
    return found


def memberships(tenants, namespaces, active, claims=()):
    confirmed = {}
    shared = personal(tenants, claims, active)
    for row in tenants:
        meta, spec, status = row['metadata'], row['spec'], row.get('status',{})
        org = meta['name']
        if (org not in active or spec.get('lifecycle') != 'Active' or meta.get('deletionTimestamp')
            or status.get('observedGeneration') != meta['generation']
            or not any(x['type']=='Ready' and x['status']=='True' for x in status.get('conditions',[]))):
            continue
        for name in status.get('managedNamespaces',[]):
            # A contested namespace cannot suppress evidence for other tenants.
            confirmed[name] = org if confirmed.get(name,org)==org else None
    for row in namespaces:
        meta = row['metadata']
        name, labels = meta['name'], meta.get('labels',{})
        tenant = confirmed.get(name)
        if name not in confirmed and shared.get(name):
            org, uid, runtime = shared[name]
            if meta['uid']==uid and meta.get('annotations',{}).get('tenancy.re8ch.com/tenant-uid')==runtime:
                tenant = org
        if (not tenant or meta.get('deletionTimestamp') or row['status']['phase']!='Active'
            or labels.get('tenancy.re8ch.com/managed')!='true'
            or labels.get('tenancy.re8ch.com/managed-by')!='tenant-control-controller'
            or labels.get('tenancy.re8ch.com/tenant')!=tenant or labels.get('saas.re8ch.com/tenant')!=tenant
            or labels.get('re8ch.com/tenant',tenant)!=tenant):
            continue
        yield dict(namespace=name,tenant_ref=tenant,uid=str(uuid.UUID(meta['uid'])))


def read_cost(payload):
    if payload.get('code')!=200 or len(payload['data'])!=1 or payload.get('warnings'):
        raise ValueError('incomplete allocation')
    result={}
    for name, item in payload['data'][0].items():
        if name.startswith('__') or (item.get('properties') or {}).get('namespace')!=name:
            continue
        if item.get('minutes',1) <= 0:
            continue
        entry = {'start':item['start'],'end':item['end']}
        for field in ('cpuCoreHours','ramByteHours','gpuHours','pvByteHours','totalCost'):
            num = item.get(field)
            if num is not None:
                if not math.isfinite(num) or num<0:
                    raise ValueError('invalid allocation')
                entry[field]=str(num)
        result[name]=entry
    return result


def query(db, sql):
    p=subprocess.run(['runuser','-u','postgres','--','psql','-XAtq','-v','ON_ERROR_STOP=1','-d',db],
                     input=sql,capture_output=True,text=True,timeout=25)
    if p.returncode:
        raise RuntimeError('operator query failed')
    return json.loads(p.stdout)


def allocation_path(now):
    # An unfinished bucket can yield start > end and negative core hours.
    end = int(now // 60) * 60
    return ('/api/v1/namespaces/opencost/services/http:opencost:9003/proxy/allocation/compute'
            f'?window={end-3600},{end}&aggregate=namespace&resolution=1m')


def main():
    active=query('re8ch_identity',"select coalesce(json_agg(tenant_ref),'[]') from core.organizations where status='active';")
    group=kube('/apis/tenancy.re8ch.com')['preferredVersion']['groupVersion']
    owners=list(memberships(kube('/apis/'+group+'/tenants')['items'],kube('/api/v1/namespaces')['items'],active,
                            kube('/apis/'+group+'/tenantnamespaces')['items']))
    try:
        cost=read_cost(kube(allocation_path(time.time())))
    except (ValueError,KeyError,TypeError,subprocess.SubprocessError):
        cost=None
    for row in owners:
        row['allocation']=(cost or {}).get(row['namespace'])
    report=dict(confirmed=len(owners),named=None if cost is None else len(cost),
                matched=sum(bool(x['allocation']) for x in owners),accounting_posted=False)
    encode=lambda x:json.dumps(x,allow_nan=False).encode().hex()
    # Do not associate a rolling allocation with a new or reassigned namespace.
    saved=query('re8ch_billing',f"""
begin;
set local role re8ch_billing_owner;
set local lock_timeout='2s';
set local statement_timeout='10s';
create temporary table incoming on commit drop as select * from jsonb_to_recordset(
 convert_from(decode('{encode(owners)}','hex'),'UTF8')::jsonb)
 as r(namespace text,uid uuid,tenant_ref text,allocation jsonb);
delete from native_ledger.namespace_evidence e where not exists (
 select from incoming i where (i.namespace,i.uid,i.tenant_ref)=(e.namespace,e.uid,e.tenant_ref))
 or e.confirmed_at<now()-interval '5 minutes';
insert into native_ledger.namespace_evidence as e
 select namespace,uid,tenant_ref,now(),now(),null::jsonb from incoming
 on conflict(namespace) do update set confirmed_at=now(),
 allocation=(select i.allocation from incoming i where i.namespace=e.namespace and
 (i.allocation->>'start')::timestamptz>=e.confirmed_from and
 (i.allocation->>'end')::timestamptz between now()-interval '10 minutes' and now());
insert into native_ledger.cost_coverage values ('re8ch',now(),
 convert_from(decode('{encode(report)}','hex'),'UTF8')::jsonb)
 on conflict(cluster) do update set sampled_at=now(),report=excluded.report returning report;
commit;""")
    print(json.dumps(saved))


if __name__=='__main__':
    main()
