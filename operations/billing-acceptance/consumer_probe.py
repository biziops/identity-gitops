"""Ordinary native User Hub/Bifurcate consumer acceptance; no charges or cash."""
import argparse
import json
import os
from pathlib import Path
from native_fixture import Identity, request


def run(profile):
    identity = Identity(profile)
    checks = {}
    api = profile.get('billing_api_url', 'https://api.re8ch.com/payment').rstrip('/')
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
        wallet = call('POST', api+'/v1/credit-ledger/wallets', {'owner_kind':'personal','unit':'CREDITS'}, 201)
        wallet_url = api+'/v1/credit-ledger/wallets/'+wallet['id']
        position = call('GET', wallet_url)
        assert position['owner_ref'] == identity.user and position['balance'] == '0'
        inventory = call('GET', api+'/v1/credits/wallets')
        assert wallet['id'] in [w['id'] for w in inventory['wallets']]
        assert call('GET', wallet_url+'/reconciliation')['balanced'] is True
        checks['userhub_native_wallet_and_reconciliation'] = True
        projected=call('POST','https://db-ro.re8ch.com/identity/rest/v1/rpc/credits_wallets',{})
        assert any(w['id']==wallet['id'] and w['balance']=='0' and w['unit']=='CREDITS' for w in projected['wallets'])
        assert all(w['ownerKind']=='personal' and w['ownerRef']==identity.user for w in projected['wallets'])
        checks['identity_wallet_projection_matches_native_and_isolates_user'] = True
        quotas = call('GET', api+'/v1/bifurcate/resource-quotas')
        assert quotas['items'] == []
        checks['bifurcate_quota_isolation'] = True
        call('POST', api+'/v1/credit-ledger/wallets', {'owner_kind':'personal','owner_ref':'00000000-0000-4000-8000-000000000001','unit':'CREDITS'}, 403)
        checks['forged_owner_denied'] = True
        call('POST', api+'/v1/internal/bifurcate/resource-observations', {}, 401)
        checks['user_cannot_forge_platform_measurement'] = True
        code, session = request('POST', identity.url+'/token?grant_type=refresh_token', {'refresh_token':identity.refresh}, {'apikey':identity.anon})
        assert code == 200
        identity.token, identity.refresh = session['access_token'], session['refresh_token']
        user = call('GET', identity.url+'/user')
        assert user['id'] == identity.user
        call('POST', profile_url, {})
        assert call('GET', wallet_url)['balance'] == '0'
        assert call('GET', api+'/v1/bifurcate/resource-quotas')['items'] == []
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
