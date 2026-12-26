"""Ordinary native User Hub/Bifurcate consumer acceptance; no charges or cash."""
import argparse
import json
import os
from pathlib import Path
from native_fixture import Identity, request


def run(profile):
    identity = Identity(profile)
    checks = {}
    api = profile.get('identity_rest_url','https://db-rw.re8ch.com/identity/rest/v1').rstrip('/')+'/rpc'
    if not api.startswith('https://'):
        raise ValueError('verified HTTPS required')

    def call(method, url, body=None, status=200):
        code, result = request(method, url, body, {'Authorization': 'Bearer '+identity.token})
        if code != status:
            raise RuntimeError('consumer API status mismatch: '+str(code)+' '+str(result.get('code',result.get('error','unknown'))))
        return result

    try:
        identity.start()
        checks['ordinary_pg_identity_login'] = True
        profile_url = 'https://db-ro.re8ch.com/identity/rest/v1/rpc/my_profile'
        call('POST', profile_url, {})
        checks['userhub_identity_read'] = True
        def rpc(name, **args):
            return call('POST',api+'/'+name,args)
        wallet = rpc('credit_wallet_ensure',p_owner_kind='personal',p_owner_ref=identity.user,p_unit='CREDITS')
        position = rpc('credit_wallet_read',p_wallet=wallet['id'])
        assert position['owner_ref'] == identity.user and int(position['balance']) == 0
        inventory = rpc('billing_wallets')
        assert wallet['id'] in [w['id'] for w in inventory['wallets']]
        assert rpc('credit_reconcile',p_wallet=wallet['id'])['balanced'] is True
        checks['userhub_native_wallet_and_reconciliation'] = True
        projected=call('POST','https://db-ro.re8ch.com/identity/rest/v1/rpc/credits_wallets',{})
        assert any(w['id']==wallet['id'] and w['balance']=='0' and w['unit']=='CREDITS' for w in projected['wallets'])
        assert all(w['ownerKind']=='personal' and w['ownerRef']==identity.user for w in projected['wallets'])
        checks['identity_wallet_projection_matches_native_and_isolates_user'] = True
        quotas = rpc('bifurcate_resource_quotas')
        assert quotas['items'] == []
        checks['bifurcate_quota_isolation'] = True
        call('POST', api+'/credit_wallet_ensure', {'p_owner_kind':'personal','p_owner_ref':'00000000-0000-4000-8000-000000000001','p_unit':'CREDITS'}, 403)
        checks['forged_owner_denied'] = True
        call('POST', api+'/bifurcate_resource_observe', {}, 404)
        checks['user_cannot_forge_platform_measurement'] = True
        code, session = request('POST', identity.url+'/token?grant_type=refresh_token', {'refresh_token':identity.refresh}, {'apikey':identity.anon})
        assert code == 200
        identity.token, identity.refresh = session['access_token'], session['refresh_token']
        user = call('GET', identity.url+'/user')
        assert user['id'] == identity.user
        call('POST', profile_url, {})
        assert int(rpc('credit_wallet_read',p_wallet=wallet['id'])['balance']) == 0
        assert rpc('bifurcate_resource_quotas')['items'] == []
        checks['session_refresh_and_consumer_reconnect'] = True
        checks['charged_atoms_zero'] = True
    finally:
        cleanup = identity.cleanup()
        if not all(cleanup.values()):
            raise RuntimeError('ordinary identity cleanup failed')
        checks['identity_cleanup_verified'] = True
    return checks


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--profile', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(run(json.loads(args.profile.read_text()))))
