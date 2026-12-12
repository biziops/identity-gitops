"""Native customer HTTPS smoke with ordinary disposable identity and zero charge."""
import argparse
from datetime import datetime,timedelta,timezone
import json
import os
from pathlib import Path
import uuid
from native_fixture import Identity,request


def run(profile):
    identity=Identity(profile)
    cases=[]
    responses=[]
    base=profile.get('billing_api_url','https://api.re8ch.com/payment').rstrip('/')
    if not base.startswith('https://'):raise ValueError('customer API must use verified HTTPS')
    def api(name,method,path,body=None,status=200,key=None,authenticated=True):
        headers={'Authorization':'Bearer '+identity.token} if authenticated else {}
        if key:headers['Idempotency-Key']=key
        code,value=request(method,base+path,body,headers)
        assert code==status,(name,code,value.get('error') if isinstance(value,dict) else None)
        cases.append({'case':name,'http':code,'passed':True})
        responses.append({'method':method,'path':path,'status':code,'body':value})
        return value
    try:
        identity.start()
        api('unauthenticated-wallet-denied','POST','/v1/credit-ledger/wallets',
            {'owner_kind':'personal','unit':'CREDITS'},401,authenticated=False)
        wallet=api('native-personal-wallet','POST','/v1/credit-ledger/wallets',
            {'owner_kind':'personal','unit':'CREDITS'},201)
        assert wallet['balance']=='0'
        api('forged-owner-denied','POST','/v1/credit-ledger/wallets',
            {'owner_kind':'personal','owner_ref':str(uuid.uuid4()),'unit':'CREDITS'},403)
        token=uuid.uuid4().hex
        model=api('native-private-model','POST','/v1/bifurcate/models',
            {'owner_account':wallet['id'],'name':'native-published-'+token,'revision':'1',
             'meter':'requests','measurement_unit':'request','bundle_quantity':'1','price_atoms':'0','public':False},201)
        read=api('read-model-binding','GET','/v1/bifurcate/models/'+model['id'])
        assert read['credit_unit']=='CREDITS'
        now=datetime.now(timezone.utc);start=(now-timedelta(minutes=1)).isoformat();end=(now+timedelta(minutes=10)).isoformat()
        quota=api('native-zero-budget-quota','POST','/v1/bifurcate/quotas',
            {'model':model['id'],'wallet':wallet['id'],'resource_ref':'acceptance:'+token,
             'capacity':'1','starts':start,'ends':end,'allow_provider':False,'budget_atoms':'0'},201,token)
        m=api('native-exact-measurement','POST','/v1/bifurcate/measurements',
            {'quota':quota['id'],'event_id':token,'quantity':'0.1','start':start,
             'end':(now-timedelta(seconds=1)).isoformat(),'evidence_sha256':'c'*64},201)
        assert m['charge_atoms']=='0'
        api('native-settlement','POST','/v1/bifurcate/measurements/'+m['id']+'/settle')
        api('zero-charge-refund-denied','POST','/v1/bifurcate/measurements/'+m['id']+'/refunds',
            {'amount':'1'},400,token+'refund')
        api('native-quota-close','POST','/v1/bifurcate/quotas/'+quota['id']+'/close')
        assert api('native-quota-reconciles','GET','/v1/bifurcate/quotas/'+quota['id']+'/reconciliation')['balanced']
        assert api('native-wallet-reconciles','GET','/v1/credit-ledger/wallets/'+wallet['id']+'/reconciliation')['balanced']
        assert api('no-charge-balance','GET','/v1/credit-ledger/wallets/'+wallet['id'])['balance']=='0'
        assert api('unrelated-resource-observations-hidden','GET','/v1/bifurcate/resource-quotas')['items']==[]
        api('user-cannot-claim-platform-observation','POST','/v1/internal/bifurcate/resource-observations',{},401)
        pool=api('native-owned-credit-pool','POST','/v1/credit-ledger/funds-pools',{'owner_account':wallet['id'],'name':'native-pool-'+token},201)
        pp='/v1/credit-ledger/funds-pools/'+pool['id']
        assert api('native-pool-read','GET',pp)['balanced']
        assert api('native-pool-reconciliation','GET',pp+'/reconciliation')['balanced']
        api('unfunded-pool-deposit-denied','POST',pp+'/deposits',{'wallet':wallet['id'],'amount':'1'},409,token+'deposit')
        api('unfunded-pool-withdrawal-denied','POST',pp+'/withdrawals',{'wallet':wallet['id'],'amount':'1'},409,token+'withdraw')
        assert api('unfunded-pool-remains-empty','GET',pp)['accounts']==[]
        api('direct-cash-topup-disabled','POST','/v1/credits/topups',
            {'wallet_id':wallet['id'],'amount_minor':1,'currency':'CNY','connector':'wechatpay'},410,token+'cash')
        return {'schema':'biziops.published-native-smoke/v1','cases':cases,'passed':len(cases),
            'responses':responses,'identity_cleanup_verified':True,'ordinary_native_identity':True,'endpoint':'customer-public-https','credit_charge_atoms':'0','external_cash':False}
    finally:
        cleanup=identity.cleanup()
        if not all(cleanup.values()):raise RuntimeError('native test identity cleanup failed')


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--profile',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    args=p.parse_args();report=run(json.loads(args.profile.read_text()));
    with os.fdopen(os.open(args.output,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600),'w') as output:output.write(json.dumps(report,indent=2)+'\n')
    print(json.dumps({k:v for k,v in report.items() if k not in ('cases','responses')}))
