"""The actual Identity bundle must admit credentialed production login requests."""
from pathlib import Path
import yaml

ROOT=Path(__file__).resolve().parents[1]

def cors(path, request_path='/auth/v1'):
    route=next(d for d in yaml.safe_load_all((ROOT/path).read_text()) if d and d.get('kind')=='HTTPRoute' and d['metadata']['name']=='re8ch-supabase-auth-db-rw')
    rule=next(r for r in route['spec']['rules'] if any(m.get('path',{}).get('value')==request_path for m in r.get('matches',[])))
    return next(f['cors'] for f in rule['filters'] if f['type']=='CORS')


def test_stalwart_admin_browser_token_exchange_has_an_exact_origin_policy():
    path='/auth/v1/oauth/token'
    source=cors('clusters/re8ch/supplier-runtime.yaml', path)
    release=cors('releases/identity-access-domain-supabase-identity/resources.yaml', path)
    assert source == release
    assert source['allowOrigins'] == ['https://stalwart-admin.service.re8ch.com']
    assert set(source['allowMethods']) == {'POST', 'OPTIONS'}
    assert {h.lower() for h in source['allowHeaders']} == {'content-type'}
    assert not source.get('allowCredentials', False)

    objects=yaml.safe_load_all((ROOT/'releases/identity-access-domain-supabase-identity/resources.yaml').read_text())
    route=next(d for d in objects if d and d.get('kind')=='HTTPRoute' and d['metadata']['name']=='re8ch-supabase-auth-db-rw')
    rule=next(r for r in route['spec']['rules'] if any(m.get('path',{}).get('value')==path for m in r.get('matches',[])))
    assert rule['matches'] == [{'path': {'type': 'Exact', 'value': path}}]
    assert rule['backendRefs'] == [{'name': 'tenant-api', 'namespace': 'tenant-infrastructure', 'port': 80}]
    rewrite=next(f['urlRewrite'] for f in rule['filters'] if f['type']=='URLRewrite')
    assert rewrite['path'] == {'replaceFullPath': '/oauth/token/compat', 'type': 'ReplaceFullPath'}

def test_login_origin_and_credentials_are_in_source_and_published_bundle():
    source=cors('clusters/re8ch/supplier-runtime.yaml')
    release=cors('releases/identity-access-domain-supabase-identity/resources.yaml')
    assert source==release
    assert source['allowCredentials'] is True
    assert 'https://auth.re8ch.com' in source['allowOrigins']
    assert '*' not in source['allowOrigins']
    assert {'GET','POST','OPTIONS'}<=set(source['allowMethods'])
    assert {'authorization','content-type','apikey'}<=set(h.lower() for h in source['allowHeaders'])


def test_credentialed_origin_probe_rejects_the_reported_wildcard_failure():
    import importlib.util
    import pytest
    path=ROOT/'operations/billing-acceptance/browser_origin_probe.py'
    spec=importlib.util.spec_from_file_location('browser_origin_probe',path)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    module.verify({'Access-Control-Allow-Origin':module.ORIGIN,'Access-Control-Allow-Credentials':'true'})
    for origin in ['*','https://biziops.github.io','']:
        with pytest.raises(ValueError):
            module.verify({'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Credentials':'true'})
