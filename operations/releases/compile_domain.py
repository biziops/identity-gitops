#!/usr/bin/env python3
"""Compile bounded namespace releases using service-backend's existing SSA format.

No runtime planner: checked-in contracts and exact RBAC are deterministic outputs.
Secrets, encrypted data, Helm and unsupported scopes remain explicit migration work.
"""
import argparse
import hashlib
import json
import subprocess
from collections import defaultdict
from pathlib import Path
import yaml
from operation_materialize import state_configmap_name
from profile import REPOSITORY, ENVIRONMENT, AUDIENCE, GROUP, SIGNER, WORKFLOW
from unified_bundle import canonical, digest, compile_bundle, object_identity
ROOT = Path(__file__).resolve().parents[2]
DOMAIN = ENVIRONMENT.removeprefix('release-executor-')
PREFIX = ('observability' if DOMAIN == 'observability-metering' else DOMAIN) + '-domain-'
ACCESS_POLICY_REVISIONS = {'supabase-identity': 'openoauth-job-v2'}
PLURALS = {'ServiceAccount':'serviceaccounts','Service':'services','ConfigMap':'configmaps','PersistentVolumeClaim':'persistentvolumeclaims','Deployment':'deployments','StatefulSet':'statefulsets','DaemonSet':'daemonsets','Job':'jobs','CronJob':'cronjobs','HorizontalPodAutoscaler':'horizontalpodautoscalers','PodDisruptionBudget':'poddisruptionbudgets','NetworkPolicy':'networkpolicies','Ingress':'ingresses','EndpointSlice':'endpointslices','HTTPRoute':'httproutes','CiliumNetworkPolicy':'ciliumnetworkpolicies','Role':'roles','RoleBinding':'rolebindings','MCPServer':'mcpservers','ResourceQuota':'resourcequotas'}
CUSTOM_TYPES = json.loads((ROOT/'operations/releases/resource-types.json').read_text())
TRANSFERRED = json.loads((ROOT/'operations/releases/transferred-authorities.json').read_text())
FLUX_GROUPS = {'source.toolkit.fluxcd.io','helm.toolkit.fluxcd.io','kustomize.toolkit.fluxcd.io','notification.toolkit.fluxcd.io','image.toolkit.fluxcd.io'}
RETIREMENTS = {
    'payments': {
        'apps/Deployment/payments/hyperswitch-hyperswitch-server',
        'apps/Deployment/payments/hyperswitch-control-center',
        'apps/StatefulSet/payments/hyperswitch-redis-master',
        'core/Service/payments/hyperswitch-hyperswitch-server',
        'core/Service/payments/hyperswitch-control-center',
        'core/Service/payments/hyperswitch-redis-master',
        'core/Service/payments/hyperswitch-redis-replicas',
        'core/Service/payments/hyperswitch-redis-headless',
        'core/ConfigMap/payments/hyperswitch-redis-scripts',
        'core/ConfigMap/payments/hyperswitch-redis-health',
        'core/ConfigMap/payments/hyperswitch-redis-configuration',
        'apps/StatefulSet/payments/hyperswitch-redis-replicas',
        'apps/Deployment/payments/hyperswitch-web',
        'core/ConfigMap/payments/hyperswitch-superposition-schema',
        'core/ConfigMap/payments/hyperswitch-superposition-seed',
        'apps/Deployment/payments/hyperswitch-superposition',
        'core/Service/payments/hyperswitch-superposition',
        'core/Service/payments/hyperswitch-web',
        'gateway.networking.k8s.io/HTTPRoute/payments/hyperswitch-control-center-public',
        'gateway.networking.k8s.io/HTTPRoute/payments/hyperswitch-router-public',
        'gateway.networking.k8s.io/HTTPRoute/payments/hyperswitch-web-public',
    },
}
# A finished Job with a TTL disappears, and the next release would create it and run its SQL again.
# Remove such a Job from this list once it has succeeded, unless its SQL is safe to repeat.
PUBLISHABLE_ONE_SHOT_JOBS = {
    "batch/Job/supabase-identity/supabase-resource-tree-v1",
    "batch/Job/supabase-identity/supabase-resource-tree-rollback-v1",
    "batch/Job/supabase-identity/supabase-sign-in-feedback-v1",
    "batch/Job/supabase-identity/supabase-sign-in-feedback-rollback-v1",
    "batch/Job/supabase-identity/supabase-oauth-client-type-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-approval-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-collaboration-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-direct-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-eighti-meta-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-installed-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-invocation-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-native-mcp-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-openapi-grant-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-provider-v1",
    "batch/Job/supabase-pg-re8ch/billing-catalog-publication-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-confirm-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-health-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-hive-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-inbox-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-install-v2",
    "batch/Job/supabase-pg-re8ch/billing-eighti-mailcheck-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-maildiag-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-meta-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-peer-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-read-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-renew-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-resolver-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-resolver-v2",
    "batch/Job/supabase-pg-re8ch/billing-eighti-services-v1",
    "batch/Job/supabase-pg-re8ch/billing-eighti-subscription-v1",
    "batch/Job/supabase-billing/biziops-invocation-rotation-verify-v2",
    'batch/Job/supabase-identity/supabase-oauth-client-gitops-cli-v1',
    'batch/Job/supabase-pg-re8ch/supabase-billing-dynamic-mcp-catalog-v2',
    'batch/Job/supabase-identity/supabase-oauth-application-runtime-v2',
}

def group(item):
    return item['apiVersion'].split('/')[0] if '/' in item['apiVersion'] else 'core'

def contains_encrypted(value):
    if isinstance(value,dict): return 'sops' in value or any(contains_encrypted(v) for v in value.values())
    if isinstance(value,list): return any(contains_encrypted(v) for v in value)
    return isinstance(value,str) and 'ENC[AES256_GCM,' in value

def mutable_image(value):
    if isinstance(value,dict): return any((k=='image' and isinstance(v,str) and '@sha256:' not in v) or mutable_image(v) for k,v in value.items())
    if isinstance(value,list): return any(mutable_image(v) for v in value)
    return False

def release_name(namespace):
    name=PREFIX+namespace
    return name if len(name)<=63 else name[:52].rstrip('-')+'-'+hashlib.sha256(name.encode()).hexdigest()[:10]

def classify(item,reserved):
    ident=object_identity(item)
    if item['metadata'].get('namespace') in TRANSFERRED:return 'transferred-to-agent-runtime'
    if ident in reserved:return 'existing-release-contract'
    if group(item)=='rbac.authorization.k8s.io':return 'platform-owned-rbac'
    if item['kind']=='Job' and ident not in PUBLISHABLE_ONE_SHOT_JOBS:
        return 'one-shot-job-platform-owned'
    if item['kind']=='Secret':return 'secret-provisioning'
    if contains_encrypted(item):return 'restricted-cloud-decryption'
    if group(item) in FLUX_GROUPS:return 'helm-render' if item['kind']=='HelmRelease' else 'retired-flux-control-resource'
    if not item['metadata'].get('namespace'):return 'cluster-scoped-bootstrap'
    if mutable_image(item):return 'image-digest-required'
    if item['kind'] not in PLURALS and group(item)+'/'+item['kind'] not in CUSTOM_TYPES:return 'custom-resource-access-required'
    return None

def rendered(path):
    return [d for d in yaml.safe_load_all(subprocess.check_output(['kubectl','kustomize',str(path)],cwd=ROOT,text=True)) if d]

def compile_outputs():
    transfers=json.loads((ROOT/'operations/releases/authority-transfers.json').read_text())
    for namespace, transfer in transfers.items():
        source=(ROOT/transfer['sourcePath']).resolve()
        if ROOT.resolve() not in source.parents or digest(source.read_bytes()) != transfer['sourceDigest']:
            raise ValueError('authority transfer source differs from accepted payload')
        if any(d['metadata'].get('namespace') != namespace for d in yaml.safe_load_all(source.read_text()) if d):
            raise ValueError('authority transfer crosses its reviewed namespace')
    reserved=set()
    for path in sorted((ROOT/'contracts').glob('*.yaml')):
        if path.stem.startswith(PREFIX) or path.name == 'userhub-operations.yaml':continue
        contract=yaml.safe_load(path.read_text()); source=contract['spec']['source']
        if source.get('path'):
            reserved.update(object_identity(d) for d in rendered(ROOT/source['path']))
    items=rendered(ROOT/'clusters/re8ch'); by_namespace=defaultdict(list); deferred=[]; seen=set()
    for item in items:
        ident=object_identity(item)
        if ident in seen:raise ValueError('duplicate object: '+ident)
        seen.add(ident); reason=classify(item,reserved)
        if reason:deferred.append({'identity':ident,'reason':reason})
        else:by_namespace[item['metadata']['namespace']].append(item)
    files={}; access=[]; releases=[]
    for namespace,objects in sorted(by_namespace.items()):
        objects.sort(key=object_identity);name=release_name(namespace);package=ROOT/'releases'/name
        inventory=sorted(object_identity(d) for d in objects)
        retired=sorted(RETIREMENTS.get(namespace,set()))
        retired_resources={value.rsplit('/',3)[0]+'/'+value.rsplit('/',3)[1] for value in retired}
        retired_names={value.rsplit('/',1)[1] for value in retired}
        contract={'apiVersion':'delivery.re8ch.com/v1alpha1','kind':'ReleaseContract','metadata':{'name':name},'spec':{
            'authorityDomain':DOMAIN,'target':{'cluster':'re8ch','namespace':namespace},
            'source':{'renderer':'kustomize','revision':'github-main-reviewed','repository':REPOSITORY,'path':'releases/'+name},
            'provenance':{'repository':REPOSITORY,'workflow':WORKFLOW,'ref':'refs/heads/main','environment':ENVIRONMENT,'audience':AUDIENCE,'signer':SIGNER,'issuer':'https://token.actions.githubusercontent.com'},
            'authorization':{'fieldManager':'re8ch-release/'+name,'resources':sorted({group(d)+'/'+d['kind'] for d in objects}|retired_resources),'objectNames':sorted({d['metadata']['name'] for d in objects}|retired_names),'allowClusterScoped':False,'requireExisting':namespace not in {'supabase-identity', 'supabase-billing', 'payments', 'observability-ai', 'supabase-pg-re8ch'},'forceConflictObjects':[object_identity(d) for d in objects if d['kind'] not in {'Namespace','CustomResourceDefinition','PersistentVolume','PersistentVolumeClaim','StorageClass'}]},
            'inventory':{'digest':digest(canonical(inventory))},
            'lifecycle':{'prune':False,'healthTimeoutSeconds':300,'protectedKinds':['Namespace','CustomResourceDefinition','PersistentVolume','PersistentVolumeClaim','StorageClass'],'deletionAllowlist':retired}}}
        body=yaml.safe_dump_all(objects,sort_keys=False,explicit_start=True)
        if namespace in transfers:
            contract['spec']['authorization']['fieldManager']=transfers[namespace]['fieldManager']
            contract['spec']['authorization']['forceConflictObjects']=[object_identity(d) for d in objects if d['kind'] not in {'Namespace','CustomResourceDefinition','PersistentVolume','PersistentVolumeClaim','StorageClass'}] if namespace == 'payments' else []
        compile_bundle(contract,body.encode()) # use the existing validator, never a weaker parallel format
        files[package/'resources.yaml']=body
        files[package/'kustomization.yaml']=yaml.safe_dump({'apiVersion':'kustomize.config.k8s.io/v1beta1','kind':'Kustomization','resources':['resources.yaml']},sort_keys=False)
        files[ROOT/'contracts'/f'{name}.yaml']=yaml.safe_dump(contract,sort_keys=False)
        state=state_configmap_name(name);rules=defaultdict(set)
        for d in objects:
            # The verifiers and recurring peer lease have independent, revocable publication access.
            if namespace == "supabase-pg-re8ch" and d["metadata"]["name"] in {"billing-eighti-hive-v1", "billing-eighti-mailcheck-v1", "billing-eighti-maildiag-v1", "billing-eighti-mesh-v1"}:
                continue
            rules[(group(d),PLURALS.get(d['kind']) or CUSTOM_TYPES[group(d)+'/'+d['kind']])].add(d['metadata']['name'])
        rules[('core','configmaps')].add(state)
        role_rules=[]
        for (api,resource),names in sorted(rules.items()):
            verbs=['get','patch','update']
            role_rules.append({'apiGroups':['' if api=='core' else api],'resources':[resource],'resourceNames':sorted(names),'verbs':verbs})
            # Kubernetes cannot authorize create by resourceName because the
            # object name is not part of the authorization attributes. The
            # signed contract and executor enforce the exact object allowlist.
            if namespace in {'supabase-identity', 'supabase-billing', 'payments', 'observability-ai', 'supabase-pg-re8ch'}:
                role_rules.append({'apiGroups':['' if api=='core' else api],
                                   'resources':[resource],'verbs':['create']})
        retired_rules=defaultdict(set)
        for value in retired:
            api,kind,_,object_name=value.rsplit('/',3)
            retired_rules[(api,PLURALS.get(kind) or CUSTOM_TYPES[api+'/'+kind])].add(object_name)
        for (api,resource),names in sorted(retired_rules.items()):
            role_rules.append({'apiGroups':['' if api=='core' else api],'resources':[resource],
                               'resourceNames':sorted(names),'verbs':['get','delete']})
        access += [{'apiVersion':'v1','kind':'ConfigMap','metadata':{'name':state,'namespace':namespace,'labels':{'delivery.re8ch.com/state':'accepted','delivery.re8ch.com/authority-domain':DOMAIN}}},
          {'apiVersion':'rbac.authorization.k8s.io/v1','kind':'Role','metadata':{
              'name':name,'namespace':namespace,
              **({'annotations':{'delivery.re8ch.com/access-policy-revision':ACCESS_POLICY_REVISIONS[namespace]}}
                 if namespace in ACCESS_POLICY_REVISIONS else {})},'rules':role_rules},
          {'apiVersion':'rbac.authorization.k8s.io/v1','kind':'RoleBinding','metadata':{'name':name,'namespace':namespace},'roleRef':{'apiGroup':'rbac.authorization.k8s.io','kind':'Role','name':name},'subjects':[{'apiGroup':'rbac.authorization.k8s.io','kind':'Group','name':GROUP}]}]
        releases.append({'name':name,'namespace':namespace,'objects':len(objects),'contract':'contracts/'+name+'.yaml'})
    retired=list(yaml.safe_load_all((ROOT/'operations/releases/retired-authority-access.yaml').read_text()))
    for role in retired:
        if role['kind'] != 'Role' or role['metadata']['namespace'] not in TRANSFERRED or any(rule['verbs'] != ['get'] for rule in role['rules']):
            raise ValueError('retired authority must retain audit-only access')
    files[ROOT/'operations/releases/domain-access.yaml']=yaml.safe_dump_all(access+retired,sort_keys=False,explicit_start=True)
    files[ROOT/'operations/releases/domain-cohort.json']=json.dumps({'domain':DOMAIN,'sourceObjects':len(items),'releases':releases,'publishableObjects':sum(len(v) for v in by_namespace.values()),'deferred':sorted(deferred,key=lambda x:x['identity'])},indent=2)+'\n'
    return files

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--check',action='store_true');args=parser.parse_args()
    files=compile_outputs()
    expected=set(files)
    stale=[p for pattern in ['contracts/'+PREFIX+'*.yaml','releases/'+PREFIX+'*/*'] for p in ROOT.glob(pattern) if p not in expected]
    if args.check:
        stale += [p for p,s in files.items() if not p.exists() or p.read_text()!=s]
        if stale:raise SystemExit('regenerate domain cohort: '+', '.join(str(p.relative_to(ROOT)) for p in stale))
    else:
        for p in stale:p.unlink()
        for p,s in files.items():p.parent.mkdir(parents=True,exist_ok=True);p.write_text(s)
    print('validated deterministic domain cohort:',DOMAIN)
if __name__=='__main__':main()
