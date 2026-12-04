from pathlib import Path
import yaml
ROOT=Path(__file__).resolve().parents[1]

def test_activation_is_only_existing_gotrue_two_env_values():
    patch=yaml.safe_load((ROOT/'clusters/re8ch/gitops-cli-hook-activation.yaml').read_text())
    assert patch['metadata']=={'name':'supabase-identity-auth','namespace':'supabase-identity'}
    container=patch['spec']['template']['spec']['containers'][0]
    assert set(container)=={'name','env'} and container['name']=='auth'
    assert container['env']==[
        {'name':'GOTRUE_HOOK_CUSTOM_ACCESS_TOKEN_ENABLED','value':'true'},
        {'name':'GOTRUE_HOOK_CUSTOM_ACCESS_TOKEN_URI','value':'pg-functions://postgres/auth/gitops_cli_access_token_hook'}]
    documents=list(yaml.safe_load_all((ROOT/'releases/identity-access-domain-supabase-identity/resources.yaml').read_text()))
    auth=next(d for d in documents if d['kind']=='Deployment' and d['metadata']['name']=='supabase-identity-auth')
    published=auth['spec']['template']['spec']['containers'][0]
    assert published['image']=='registry.re8ch.com/auth/supabase-auth:v2.196.0@sha256:1ac1f43d16100d8c89ad39462e3e1d9e25fb121ccdd6748f2766b34cd0edf1c2'
    assert all(e in published['env'] for e in container['env'])
