"""The actual Identity bundle must admit credentialed production login requests."""
from pathlib import Path
import yaml

ROOT=Path(__file__).resolve().parents[1]

def cors(path):
    route=next(d for d in yaml.safe_load_all((ROOT/path).read_text()) if d and d.get('kind')=='HTTPRoute' and d['metadata']['name']=='re8ch-supabase-auth-db-rw')
    rule=next(r for r in route['spec']['rules'] if any(m.get('path',{}).get('value')=='/auth/v1' for m in r.get('matches',[])))
    return next(f['cors'] for f in rule['filters'] if f['type']=='CORS')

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
