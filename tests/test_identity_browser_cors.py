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
