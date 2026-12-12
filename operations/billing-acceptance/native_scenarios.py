"""Native HTTP acceptance against an operator-owned disposable fixture socket.

Genesis is isolated test setup; it is never external-payment evidence.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import socket
import uuid


class Scenarios:
    def __init__(self, root):
        self.root, self.results = root, []
        self.responses = []
        self.run = uuid.uuid4().hex[:12]

    def command(self, command):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.connect(str(self.root/'native.sock'))
            client.sendall((json.dumps(command)+'\n').encode())
            result = json.loads(client.makefile().readline())
        if 'fixture_error' in result:
            raise AssertionError(result['fixture_error'])
        return result

    def api(self, name, actor, method, path, body=None, key=None, status=200):
        command = {'action':'request','actor':actor,'method':method,'path':path}
        if body is not None:
            command['body'] = body
        if key:
            command['key'] = self.run+':'+key
        result = self.command(command)
        assert result['http'] == status, (name,result)
        self.results.append({'case':name,'http':status,'passed':True})
        self.responses.append({'method':method,'path':path,'status':status,'body':result['body']})
        return result['body']

    def execute(self):
        a, b = 'ACCEPT_A_'+self.run.upper(), 'ACCEPT_B_'+self.run.upper()
        for unit,scale in ((a,0),(b,2)):
            assert self.command({'action':'register_unit','unit':unit,'minor_scale':scale})['http']==200
        wallets = {}
        for actor in ('consumer','provider','foreign'):
            wallets[actor] = self.api('ordinary-wallet-'+actor,actor,'POST','/v1/credit-ledger/wallets',
                {'owner_kind':'personal','unit':a},status=201)['id']
        self.command({'action':'genesis','wallet':wallets['consumer'],'unit':a,'amount':'10000'})
        self.api('direct-cash-topup-rejected','consumer','POST','/v1/credits/topups',{'wallet_id':wallets['consumer'],'amount_minor':100,'currency':'CNY','connector':'wechatpay'},'cash-topup',410)
        model_body = {'owner_account':wallets['provider'],'name':'native-'+self.run,'revision':'1','meter':'tokens',
            'measurement_unit':'token','bundle_quantity':'1000','price_atoms':'100','public':True}
        model = self.api('register-user-model','provider','POST','/v1/bifurcate/models',model_body,status=201)
        replay = self.api('model-exact-replay','provider','POST','/v1/bifurcate/models',model_body,status=201)
        assert model == replay, 'model replay must preserve its API representation'
        self.api('immutable-model-conflict','provider','POST','/v1/bifurcate/models',{**model_body,'price_atoms':'101'},status=409)
        now = datetime.now(timezone.utc)
        start,end = (now-timedelta(minutes=2)).isoformat(), (now+timedelta(hours=1)).isoformat()
        quota_body = {'model':model['id'],'wallet':wallets['consumer'],'resource_ref':'native:'+self.run,'capacity':'10000',
            'starts':start,'ends':end,'allow_provider':True,'budget_atoms':'1000'}
        q = self.api('reserve-credit-budget','consumer','POST','/v1/bifurcate/quotas',quota_body,'quota',201)
        assert self.api('quota-exact-replay','consumer','POST','/v1/bifurcate/quotas',quota_body,'quota',201)==q
        qp='/v1/bifurcate/quotas/'+q['id'];mp='/v1/bifurcate/measurements'
        self.api('foreign-quota-denied','foreign','GET',qp,status=403)
        self.api('quota-conflict','consumer','POST','/v1/bifurcate/quotas',{**quota_body,'capacity':'9'},'quota',409)
        measured={'quota':q['id'],'event_id':self.run+':usage','quantity':'1234.567890123','start':start,
            'end':(now-timedelta(seconds=1)).isoformat(),'evidence_sha256':'a'*64}
        self.api('foreign-measurement-denied','foreign','POST',mp,measured,status=403)
        m=self.api('exact-measurement-charge','consumer','POST',mp,measured,status=201)
        assert m['charge_atoms']=='124' and m['provider_atoms']=='112' and m['platform_atoms']=='12'
        assert self.api('measurement-replay','consumer','POST',mp,measured,status=201)==m
        self.api('measurement-conflict','consumer','POST',mp,{**measured,'quantity':'1'},status=409)
        self.api('precision-loss-rejected','consumer','POST',mp,{**measured,'quantity':'0.0000000001'},status=400)
        self.api('over-capacity-rejected','consumer','POST',mp,{**measured,'event_id':'overflow','quantity':'10001'},status=409)
        self.api('pending-close-denied','consumer','POST',qp+'/close',status=409)
        path=mp+'/'+m['id']
        with ThreadPoolExecutor(max_workers=4) as executor:
            settled=list(executor.map(lambda i:self.api('concurrent-settle-'+str(i),'provider','POST',path+'/settle'),range(4)))
        assert all(item==settled[0] for item in settled)
        self.api('consumer-cannot-approve-refund','consumer','POST',path+'/refunds',{'amount':'24'},'refund1',403)
        first=self.api('partial-refund','provider','POST',path+'/refunds',{'amount':'24'},'refund1',201)
        assert self.api('refund-replay','provider','POST',path+'/refunds',{'amount':'24'},'refund1',201)==first
        self.api('refund-conflict','provider','POST',path+'/refunds',{'amount':'25'},'refund1',409)
        self.api('over-refund-denied','provider','POST',path+'/refunds',{'amount':'101'},'refund-over',400)
        self.api('remaining-full-refund','provider','POST',path+'/refunds',{'amount':'100'},'refund2',201)
        closed=self.api('close-releases-escrow','consumer','POST',qp+'/close')
        assert self.api('close-replay','consumer','POST',qp+'/close')==closed
        self.api('closed-quota-denied','consumer','POST',mp,{**measured,'event_id':'closed'},status=400)
        read=self.api('physical-usage-survives-refund','consumer','GET',qp)
        assert read['consumed']=='1234.567890123' and read['escrow_balance']=='0'
        assert self.api('quota-reconciliation','consumer','GET',qp+'/reconciliation')['balanced'] is True
        for actor in ('consumer','provider'):
            wallet='/v1/credit-ledger/wallets/'+wallets[actor]
            assert self.api('refund-restores-'+actor,actor,'GET',wallet)['balance']==('10000' if actor=='consumer' else '0')
            rec=self.api('wallet-reconciles-'+actor,actor,'GET',wallet+'/reconciliation')
            assert rec['balanced'] and rec['missing_transfers']=='0'
        for actor in ('consumer','provider'):
            wallets[actor+'_b']=self.api('second-currency-'+actor,actor,'POST','/v1/credit-ledger/wallets',
                {'owner_kind':'personal','unit':b},status=201)['id']
        self.command({'action':'genesis','wallet':wallets['provider_b'],'unit':b,'amount':'10000'})
        pool=self.api('create-pool','provider','POST','/v1/credit-ledger/funds-pools',
            {'owner_account':wallets['provider'],'name':'native-'+self.run},status=201)['id']
        self.api('provide-pool-liquidity','provider','POST','/v1/credit-ledger/funds-pools/'+pool+'/deposits',
            {'wallet':wallets['provider_b'],'amount':'5000'},'deposit',201)
        quote=self.api('explicit-exchange-quote','provider','POST','/v1/credit-ledger/exchange-quotes',
            {'pool':pool,'from':a,'to':b,'numerator':'3','denominator':'2','expires':end},status=201)['id']
        exchange={'quote':quote,'from_account':wallets['consumer'],'to_account':wallets['consumer_b'],'amount':'101'}
        x=self.api('pool-only-exchange','consumer','POST','/v1/credit-ledger/exchanges',exchange,'exchange',201)
        assert x['amount_out']=='151'
        assert self.api('exchange-replay','consumer','POST','/v1/credit-ledger/exchanges',exchange,'exchange',201)==x
        self.api('exchange-conflict','consumer','POST','/v1/credit-ledger/exchanges',{**exchange,'amount':'102'},'exchange',409)
        self.api('foreign-exchange-denied','foreign','POST','/v1/credit-ledger/exchanges',exchange,'foreign',403)
        self.api('insufficient-liquidity-rollback','consumer','POST','/v1/credit-ledger/exchanges',{**exchange,'amount':'5000'},'illiquid',409)
        for actor,key,want in [('consumer','consumer','9899'),('consumer','consumer_b','151'),('provider','provider_b','5000')]:
            wallet='/v1/credit-ledger/wallets/'+wallets[key]
            assert self.api('exact-unit-balance-'+key,actor,'GET',wallet)['balance']==want
            rec=self.api('per-unit-reconciliation-'+key,actor,'GET',wallet+'/reconciliation')
            assert rec['balanced'] and rec['missing_transfers']=='0'
        self.api('cross-unit-quota-denied','consumer','POST','/v1/bifurcate/quotas',
            {**quota_body,'wallet':wallets['consumer_b']},'wrong-unit',400)
        pool_path='/v1/credit-ledger/funds-pools/'+pool
        assert self.api('owner-pool-reconciliation','provider','GET',pool_path+'/reconciliation')['balanced']
        self.api('foreign-pool-denied','foreign','GET',pool_path,status=403)
        self.api('foreign-beneficiary-denied','provider','POST',pool_path+'/withdrawals',{'wallet':wallets['consumer_b'],'amount':'1'},'foreign-withdraw',403)
        for key,amount in [('provider','101'),('provider_b','4849')]:
            payload={'wallet':wallets[key],'amount':amount}
            receipt=self.api('return-owned-liquidity-'+key,'provider','POST',pool_path+'/withdrawals',payload,'withdraw-'+key,201)
            assert self.api('withdrawal-replay-'+key,'provider','POST',pool_path+'/withdrawals',payload,'withdraw-'+key,201)==receipt
        self.api('withdrawal-conflict','provider','POST',pool_path+'/withdrawals',{'wallet':wallets['provider'],'amount':'100'},'withdraw-provider',409)
        self.api('empty-pool-cannot-overdraw','provider','POST',pool_path+'/withdrawals',{'wallet':wallets['provider'],'amount':'1'},'withdraw-empty',409)
        treasury=self.api('released-pool-reconciles','provider','GET',pool_path)
        assert treasury['balanced'] and all(a['balance_atoms']=='0' for a in treasury['accounts'])
        # Exact signed-bigint boundary: a valid incoming settlement must never
        # commit a balance that the public API cannot subsequently represent.
        unit='ACCEPT_BOUND_'+self.run.upper()
        assert self.command({'action':'register_unit','unit':unit})['http']==200
        bound={}
        for actor in ('consumer','provider'):
            bound[actor]=self.api('boundary-wallet-'+actor,actor,'POST','/v1/credit-ledger/wallets',
                {'owner_kind':'personal','unit':unit},status=201)['id']
        self.command({'action':'genesis','wallet':bound['consumer'],'unit':unit,'amount':'9223372036854775807'})
        # GnuCash has a signed numerator: the issuance counter-position must
        # remain representable too, rather than reaching positive 2^63.
        try:
            self.command({'action':'genesis','wallet':bound['provider'],'unit':unit,'amount':'1'})
        except AssertionError as rejected:
            assert 'signed bigint range' in str(rejected)
        else:
            raise AssertionError('unrepresentable issuance counter-position committed')
        assert self.api('issuance-overflow-preserves-wallet','provider','GET','/v1/credit-ledger/wallets/'+bound['provider'])['balance']=='0'
        assert self.api('issuance-overflow-reconciles','provider','GET','/v1/credit-ledger/wallets/'+bound['provider']+'/reconciliation')['balanced']
        assert self.api('bigint-output-exact','consumer','GET','/v1/credit-ledger/wallets/'+bound['consumer'])['balance']=='9223372036854775807'
        assert self.api('bigint-wallet-reconciles','consumer','GET','/v1/credit-ledger/wallets/'+bound['consumer']+'/reconciliation')['balanced']
        self.exact_rationals()
        return {'schema':'biziops.native-credit-acceptance/v1','cases':self.results,'passed':len(self.results),
            'real_native_idp':True,'ordinary_accounts':3,'real_omniledger':False,'real_gnucash_book':True,'ledger_writer':'postgresql-serializable','isolated_database':True,
            'external_cash_transacted':False,'official_provider_sandbox':'not-tested'}

    def exact_rationals(self):
        now=datetime.now(timezone.utc);start=(now-timedelta(minutes=1)).isoformat();end=(now+timedelta(hours=1)).isoformat()
        maximum=9223372036854775807
        def wallets(name,consumer_amount,provider_amount):
            unit='ACCEPT_'+name+'_'+self.run.upper()
            assert self.command({'action':'register_unit','unit':unit})['http']==200
            result={'unit':unit}
            for actor,amount in [('consumer',consumer_amount),('provider',provider_amount)]:
                result[actor]=self.api(name+'-wallet-'+actor,actor,'POST','/v1/credit-ledger/wallets',{'owner_kind':'personal','unit':unit},status=201)['id']
                if amount:self.command({'action':'genesis','wallet':result[actor],'unit':unit,'amount':str(amount)})
            return result
        def measure(name,w,price,bundle,quantity,budget):
            model=self.api(name+'-model','provider','POST','/v1/bifurcate/models',{'owner_account':w['provider'],'name':name+self.run,'revision':'1','meter':'exact.'+name,'measurement_unit':'unit','bundle_quantity':bundle,'price_atoms':str(price),'public':True},status=201)
            q=self.api(name+'-reserve','consumer','POST','/v1/bifurcate/quotas',{'model':model['id'],'wallet':w['consumer'],'resource_ref':'exact:'+self.run,'capacity':quantity,'starts':start,'ends':end,'allow_provider':True,'budget_atoms':str(budget)},name+'-quota',201)
            m=self.api(name+'-measurement','consumer','POST','/v1/bifurcate/measurements',{'quota':q['id'],'event_id':self.run+name,'quantity':quantity,'start':start,'end':(now-timedelta(seconds=1)).isoformat(),'evidence_sha256':'d'*64},status=201)
            return q,m
        w=wallets('CEIL',10,0);q,m=measure('ceil',w,1,'100000000000000000000','200000000000000000001',3)
        assert m['charge_atoms']=='3',('rational ceil must not undercharge',m['charge_atoms'])
        mp='/v1/bifurcate/measurements/'+m['id'];self.api('rational-ceil-settle','provider','POST',mp+'/settle')
        self.api('rational-ceil-refund','provider','POST',mp+'/refunds',{'amount':'3'},'ceil-refund',201)
        self.api('rational-ceil-close','consumer','POST','/v1/bifurcate/quotas/'+q['id']+'/close')
        w=wallets('FEE',maximum,0);q,m=measure('fee',w,maximum,'1','1',maximum)
        fee=maximum//10
        assert m['platform_atoms']==str(fee) and m['provider_atoms']==str(maximum-fee),m
        mp='/v1/bifurcate/measurements/'+m['id'];self.api('large-fee-settlement','provider','POST',mp+'/settle')
        partial=self.api('large-original-split-refund','provider','POST',mp+'/refunds',{'amount':str(maximum-1)},'fee-partial',201)
        assert partial['platform_atoms']==str(fee-1),partial
        final=self.api('last-refund-atom','provider','POST',mp+'/refunds',{'amount':'1'},'fee-final',201)
        assert final['platform_atoms']=='1',final
        self.api('large-fee-close','consumer','POST','/v1/bifurcate/quotas/'+q['id']+'/close')
        assert self.api('large-refund-balance-exact','consumer','GET','/v1/credit-ledger/wallets/'+w['consumer'])['balance']==str(maximum)
        assert self.api('large-refund-reconciles','consumer','GET','/v1/credit-ledger/wallets/'+w['consumer']+'/reconciliation')['balanced']
        a=wallets('FXA',maximum,0);b=wallets('FXB',0,maximum)
        pool=self.api('large-fx-pool','provider','POST','/v1/credit-ledger/funds-pools',{'owner_account':b['provider'],'name':'exact-fx-'+self.run},status=201)['id']
        self.api('large-fx-liquidity','provider','POST','/v1/credit-ledger/funds-pools/'+pool+'/deposits',{'wallet':b['provider'],'amount':str(maximum)},'large-deposit',201)
        quote=self.api('large-fx-quote','provider','POST','/v1/credit-ledger/exchange-quotes',{'pool':pool,'from':a['unit'],'to':b['unit'],'numerator':'1','denominator':'2','expires':end},status=201)['id']
        x=self.api('large-fx-floor-exact','consumer','POST','/v1/credit-ledger/exchanges',{'quote':quote,'from_account':a['consumer'],'to_account':b['consumer'],'amount':str(maximum)},'large-fx',201)
        assert x['amount_out']==str(maximum//2),('rational floor must not overpay',x['amount_out'])
        assert self.api('large-fx-balance-exact','consumer','GET','/v1/credit-ledger/wallets/'+b['consumer'])['balance']==str(maximum//2)
        assert self.api('large-fx-reconciles','consumer','GET','/v1/credit-ledger/wallets/'+b['consumer']+'/reconciliation')['balanced']


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--exact-rationals-only',action='store_true')
    args=p.parse_args();suite=Scenarios(args.root)
    if args.exact_rationals_only:
        suite.exact_rationals();report={'cases':suite.results,'passed':len(suite.results),'exact_rationals':True,'external_cash':False}
    else:report=suite.execute()
    report['responses']=suite.responses
    with os.fdopen(os.open(args.output,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600),'w') as output:output.write(json.dumps(report,indent=2)+'\n')
    print(json.dumps({k:v for k,v in report.items() if k not in ('cases','responses')}))
