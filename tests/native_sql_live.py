"""Fresh upstream GoTrue and PostgREST, no application gateway or real users."""
import subprocess
import urllib.request
import uuid
from identity_users_live_contract import (ROOT, SECRET, PREFIX, containers, docker, jwt,
                                          request, sql, start_auth, wait)

try:
    auth = start_auth()
    sql("""create role installer; grant create on database postgres to installer;
           grant usage on schema auth to installer;
           grant references on auth.users to installer;
           grant select(id,user_id,not_after) on auth.sessions to installer;""")
    for module in ('identity','billing','self_service'):
        sql('set role installer;\n'+(ROOT/'postgres'/f'{module}.sql').read_text())
    rest = docker('rest', 'postgrest/postgrest:v14.12',3000,{
        'PGRST_DB_URI': f'postgres://authenticator:test-only@{PREFIX}-pg:5432/postgres',
        'PGRST_DB_SCHEMAS':'api','PGRST_DB_ANON_ROLE':'anon','PGRST_JWT_SECRET':SECRET})
    wait(rest+'/')
    credentials={'email':'member@example.com','password':uuid.uuid4().hex+'Aa!'}
    user=request(auth+'/admin/users','POST',dict(credentials,email_confirm=True,role='authenticated'),jwt({'role':'service_role'}))
    uid=uuid.UUID(user['id'])
    sql(f"""insert into core.organizations(tenant_ref,identity_ref,display_name) values ('example','example','Example');
          insert into core.organization_members(tenant_ref,user_id,role) values('example','{uid}','member');
          insert into billing.accounts(owner_kind,owner_ref,unit) values('personal','{uid}','CREDITS');""")
    session=request(auth+'/token?grant_type=password','POST',credentials)
    token=session['access_token']
    assert request(rest+'/rpc/my_organizations','POST',{},token)[0]['role']=='member'
    token=request(auth+'/token?grant_type=refresh_token','POST',{'refresh_token':session['refresh_token']})['access_token']
    assert request(rest+'/rpc/my_wallets','POST',{},token)[0]['available_atoms']=='0'
    urllib.request.urlopen(urllib.request.Request(auth+'/logout',method='POST',headers={'Authorization':'Bearer '+token})).close()
    for rpc in ('my_wallets','my_organizations'):
        assert request(rest+'/rpc/'+rpc,'POST',{},token)==[]
    print('Upstream login, organization, refresh, wallet and session revocation passed.')
finally:
    for name in reversed(containers):
        subprocess.run(['docker','rm','-f',name],stdout=subprocess.DEVNULL)
    subprocess.run(['docker','network','rm',PREFIX],stdout=subprocess.DEVNULL)
