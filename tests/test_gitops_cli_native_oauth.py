"""The native CLI registration is bounded and inert until explicit hook activation."""
from pathlib import Path
import yaml

ROOT=Path(__file__).resolve().parents[1]

def test_native_cli_seed_exact_objects_and_existing_private_owners():
    docs=list(yaml.safe_load_all((ROOT/'clusters/re8ch/gitops-cli-native-oauth.yaml').read_text()))
    assert [(d['kind'],d['metadata']['name'],d['metadata']['namespace']) for d in docs]==[
        ('ConfigMap','supabase-oauth-client-gitops-cli-v1','supabase-identity'),
        ('Job','supabase-oauth-client-gitops-cli-v1','supabase-identity')]
    pod=docs[1]['spec']['template']['spec']
    assert pod['automountServiceAccountToken'] is False
    assert docs[1]['spec']['backoffLimit']==0
    assert pod['initContainers'][0]['name']=='auth-owner'
    for c in pod['initContainers']+pod['containers']:
        assert c['image']=='docker.io/library/postgres@sha256:7c688148e5e156d0e86df7ba8ae5a05a2386aaec1e2ad8e6d11bdf10504b1fb7'
        for e in c['env']:
            if 'valueFrom' in e:assert e['valueFrom']['secretKeyRef']['name']=='supabase-identity-secrets'
    release=list(yaml.safe_load_all((ROOT/'releases/identity-access-domain-supabase-identity/resources.yaml').read_text()))
    for d in docs:assert d in release
    deployment=next(d for d in release if d['kind']=='Deployment' and d['metadata']['name']=='supabase-identity-auth')
    # Hook activation is an explicit later patch, separate from the registration seed.
    assert not any('HOOK_CUSTOM_ACCESS' in e['name'] for c in pod['initContainers']+pod['containers'] for e in c['env'])
