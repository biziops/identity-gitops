"""Render only the private migration and the stateless grant endpoint."""
from pathlib import Path
import hashlib
import yaml

here = Path(__file__).resolve().parent
workload = 'workload-grants'
ns = 'tenant-infrastructure'
image = 'registry.re8ch.com/image/re8ch-ai-operations@sha256:0ec41ae120ef12cd2e93dcd3c3560f49eae9e5c7691dfdecbbec7b66168493c1'
def render():
    cm,job = yaml.safe_load_all((here.parents[2]/'clusters/re8ch/catalog-collaboration.yaml').read_text())
    name = 'billing-catalog-workload-v1'
    for obj in (cm,job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name']=name
    cm['data']['migration.sql']=(here/'migration.sql').read_text()
    metadata={'name':workload,'namespace':ns}
    labels={'app.kubernetes.io/name':workload}
    src=(here/'gateway.py').read_text()
    code={'apiVersion':'v1','kind':'ConfigMap','metadata':dict(metadata,name=workload+'-'+hashlib.sha256(src.encode()).hexdigest()[:12]),
          'immutable':True,'data':{'gateway.py':src}}
    pod={'automountServiceAccountToken':False,'imagePullSecrets':[{'name':'harbor-registry-pull'}],
         'nodeSelector':{'kubernetes.io/hostname':'r640'},
         'securityContext':{'runAsUser':65532,'runAsGroup':65532,'runAsNonRoot':True,'fsGroup':65532,
                            'seccompProfile':{'type':'RuntimeDefault'}},
         'containers':[{'name':'gateway','image':image,'imagePullPolicy':'IfNotPresent',
          'command':['python3','-IB','/app-grant/gateway.py'],
          'ports':[{'name':'http','containerPort':8080}],
          'securityContext':{'allowPrivilegeEscalation':False,'readOnlyRootFilesystem':True,'capabilities':{'drop':['ALL']}},
          'resources':{'requests':{'cpu':'10m','memory':'32Mi'},'limits':{'cpu':'300m','memory':'96Mi'}},
          'readinessProbe':{'httpGet':{'path':'/readyz','port':'http'},'periodSeconds':4},
          'volumeMounts':[{'name':'code','mountPath':'/app-grant','readOnly':True},
                          {'name':'authority','mountPath':'/run/authority','readOnly':True}]}],
         'volumes':[{'name':'code','configMap':{'name':code['metadata']['name']}},
                    {'name':'authority','projected':{'defaultMode':288,'sources':[
                        {'secret':{'name':name,'items':[{'key':key,'path':path}]}}
                        for name,key,path in [('tenant-invocation-authority','BINDING_AUTHORITY_TOKEN','binding'),
                                              ('tenant-claim-internal-auth','TENANT_CLAIM_SERVICE_TOKEN','service')]]}}]}
    deployment={'apiVersion':'apps/v1','kind':'Deployment','metadata':metadata,'spec':{
        'replicas':1,'selector':{'matchLabels':labels},'template':{'metadata':{'labels':labels},'spec':pod}}}
    service={'apiVersion':'v1','kind':'Service','metadata':metadata,'spec':{
        'selector':labels,'ports':[{'name':'http','port':8080,'targetPort':'http'}]}}
    route={'apiVersion':'gateway.networking.k8s.io/v1','kind':'HTTPRoute','metadata':metadata,'spec':{
      'hostnames':['tools.service.re8ch.com'],
      'parentRefs':[{'name':'re8ch-gateway-canary','namespace':'kube-system','sectionName':'service-wildcard-https'}],
      'rules':[{'matches':[{'path':{'type':'Exact','value':'/grants/request'}}],
                'backendRefs':[{'name':workload,'port':8080}]}]}}
    policies = [{'apiVersion': 'networking.k8s.io/v1',
      'kind': 'NetworkPolicy',
      'metadata': {'name': 'allow-workload-grants-invocation', 'namespace': 'supabase-billing'},
      'spec': {'ingress': [{'from': [{'namespaceSelector': {'matchLabels': {'kubernetes.io/metadata.name': 'tenant-infrastructure'}},
                                      'podSelector': {'matchLabels': {'app.kubernetes.io/name': 'workload-grants'}}}],
                            'ports': [{'port': 3000, 'protocol': 'TCP'}]}],
               'podSelector': {'matchLabels': {'app.kubernetes.io/component': 'invocation-rest'}},
               'policyTypes': ['Ingress']}},
     {'apiVersion': 'networking.k8s.io/v1',
      'kind': 'NetworkPolicy',
      'metadata': {'name': 'allow-workload-grants-issuer', 'namespace': 'tenant-infrastructure'},
      'spec': {'ingress': [{'from': [{'namespaceSelector': {'matchLabels': {'kubernetes.io/metadata.name': 'tenant-infrastructure'}},
                                      'podSelector': {'matchLabels': {'app.kubernetes.io/name': 'workload-grants'}}}],
                            'ports': [{'port': 19447, 'protocol': 'TCP'}]}],
               'podSelector': {'matchLabels': {'app': 'tenant-control-controller'}},
               'policyTypes': ['Ingress']}}]
    return [cm,job,code,deployment,service,route,*policies]


def renewal():
    cm,job=render()[:2]
    name='billing-catalog-renewal-v1'
    for obj in (cm,job):
        obj['metadata']['name']=name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name']=name
    cm['data']['migration.sql']=(here/'renew.sql').read_text()
    return [cm,job]

if __name__=='__main__':
    print(yaml.safe_dump_all(render()+renewal(),sort_keys=False))
