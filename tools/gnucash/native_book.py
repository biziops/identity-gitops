"""Build an isolated book with the real GnuCash engine; never mirror live OmniLedger.

Run with distribution python3-gnucash. SQLite is a portable native SQL book;
--postgres-uri creates a separate, empty, disposable PostgreSQL book instead.
"""
import argparse
from fractions import Fraction
import json
import os
import getpass
import re
import subprocess
from pathlib import Path
from urllib.parse import urlparse

from cost_basis import estimate


def build(uri, output, initialize_empty_pg=False):
    from gnucash import Session, SessionOpenMode, Account, Transaction, Split, GncNumeric, GncCommodity
    from gnucash.gnucash_core_c import ACCT_TYPE_ASSET, ACCT_TYPE_EQUITY, ACCT_TYPE_EXPENSE, ACCT_TYPE_INCOME, ACCT_TYPE_LIABILITY
    mode=SessionOpenMode.SESSION_NEW_STORE
    if initialize_empty_pg:
        u=urlparse(uri);database=u.path.lstrip('/')
        if u.scheme!='postgres' or u.hostname is not None or u.username!=getpass.getuser() or not re.fullmatch(r'biziops_gnucash_demo_[a-zA-Z0-9_]+',database):
            raise ValueError('initialization requires local peer auth and a disposable demo database')
        sql="select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname not in ('pg_catalog','information_schema') and n.nspname not like 'pg_toast%' and n.nspname not like 'pg_temp%' and c.relkind in ('r','p','v','m','S');"
        count=subprocess.check_output(['psql','-XAt','-v','ON_ERROR_STOP=1','-d',database,'-c',sql],text=True).strip()
        purpose=subprocess.check_output(['psql','-XAt','-v','ON_ERROR_STOP=1','-d',database,'-c',"select shobj_description(oid,'pg_database') from pg_database where datname=current_database();"],text=True).strip()
        if count!='0' or purpose!='biziops-native-gnucash-demo':raise ValueError('refuse nonempty or untagged database')
        mode=SessionOpenMode.SESSION_NEW_OVERWRITE
    s=Session(uri, mode)
    try:
        s.save();book=s.book;root=book.get_root_account();table=book.get_table()
        units={}
        for code in ['COMPUTE-CREDIT','GPU-CREDIT']:
            commodity=GncCommodity(book,code+' (synthetic internal Credit)','BIZIOPS-CREDIT',code,'',1000)
            table.insert(commodity);units[code]=commodity
        units['USD']=table.lookup('CURRENCY','USD')
        account={}
        def add(path,kind,unit):
            a=Account(book);a.SetName(path);a.SetType(kind);a.SetCommodity(units[unit]);root.append_child(a)
            account[path]=a;return a
        for name,kind,unit in [
            ('Compute Credit available',ACCT_TYPE_ASSET,'COMPUTE-CREDIT'),
            ('Compute Credit reserved',ACCT_TYPE_ASSET,'COMPUTE-CREDIT'),
            ('Compute opening equity',ACCT_TYPE_EQUITY,'COMPUTE-CREDIT'),
            ('Purchased service expense',ACCT_TYPE_EXPENSE,'COMPUTE-CREDIT'),
            ('Published service income',ACCT_TYPE_INCOME,'COMPUTE-CREDIT'),
            ('GPU Credit available',ACCT_TYPE_ASSET,'GPU-CREDIT'),
            ('GPU opening equity',ACCT_TYPE_EQUITY,'GPU-CREDIT'),
            ('Published GPU service income',ACCT_TYPE_INCOME,'GPU-CREDIT'),
            ('Infrastructure provision expense',ACCT_TYPE_EXPENSE,'USD'),
            ('Estimated infrastructure payable',ACCT_TYPE_LIABILITY,'USD'),
            ('Funds pool cash - no activity',ACCT_TYPE_ASSET,'USD')]:add(name,kind,unit)
        def post(key,description,unit,legs,metadata):
            if sum(Fraction(v) for _,v in legs)!=0:raise ValueError('unbalanced transaction')
            txn=Transaction(book);txn.BeginEdit();txn.SetCurrency(units[unit]);txn.SetDate(15,1,2026)
            txn.SetNum(key);txn.SetDescription(description)
            txn.SetNotes(json.dumps({'demoOnly':True,'eventId':key,**metadata},sort_keys=True))
            for name,value in legs:
                v=Fraction(value);sp=Split(book);sp.SetParent(txn);sp.SetAccount(account[name])
                n=GncNumeric(v.numerator,v.denominator);sp.SetValue(n);sp.SetAmount(n);sp.SetMemo(key)
            txn.CommitEdit()
            if txn.GetImbalanceValue().num()!=0:raise ValueError('native engine imbalance')
        post('opening-compute','Synthetic initial internal Credit','COMPUTE-CREDIT', [('Compute Credit available','1000'),('Compute opening equity','-1000')],{'kind':'opening','cashExchange':False})
        post('reserve-001','Reserve 120 Credit for an explicitly authorized quota','COMPUTE-CREDIT',[('Compute Credit available','-120'),('Compute Credit reserved','120')],{'quotaRef':'demo-quota-001','budgetAtoms':'120000','scale':1000})
        post('settle-001','Purchased service: 60 units x 2 Credit','COMPUTE-CREDIT',[('Compute Credit reserved','-120'),('Purchased service expense','120')],{'measurementRef':'demo-measurement-buy','modelRef':'demo-purchase-model/v1','quantity':'60','unitPrice':'2','creditUnit':'COMPUTE-CREDIT'})
        post('refund-001','Original-linked partial refund: 20 Credit','COMPUTE-CREDIT',[('Compute Credit available','20'),('Purchased service expense','-20')],{'originalEventId':'settle-001','refundAtoms':'20000','cumulativeRefundAtoms':'20000','usageDeleted':False})
        post('sale-001','Published compute service: 90 units x 2 Credit','COMPUTE-CREDIT',[('Compute Credit available','180'),('Published service income','-180')],{'measurementRef':'demo-measurement-sell','modelRef':'customer-compute/v1','quantity':'90','unitPrice':'2','creditUnit':'COMPUTE-CREDIT'})
        post('opening-gpu','Synthetic GPU Credit opening','GPU-CREDIT',[('GPU Credit available','200'),('GPU opening equity','-200')],{'kind':'opening','cashExchange':False})
        post('sale-gpu-001','Published GPU service: separately priced Credit unit','GPU-CREDIT',[('GPU Credit available','50'),('Published GPU service income','-50')],{'measurementRef':'demo-gpu-sale','modelRef':'customer-gpu/v1','quantity':'5','unitPrice':'10','creditUnit':'GPU-CREDIT'})
        policy=json.loads((Path(__file__).parent/'example-cost-policy.json').read_text())
        estimates=[]
        for resource,quantity in [('cpu','3.5'),('ram','16')]:
            estimates.append(estimate(policy,quantity=quantity,quantity_unit={"cpu":"core-hour","ram":"GiB-hour"}[resource],resource=resource,device='demo-node',region='demo-region',usage_class='on-demand',at='2026-01-15T12:00:00Z'))
        raw=sum(Fraction(int(e['amountNumerator']),int(e['amountDenominator'])) for e in estimates)
        cents=(raw.numerator*100+raw.denominator-1)//raw.denominator
        post('cost-provision-001','DEMO estimated infrastructure provision (not an invoice or payment)','USD',[('Infrastructure provision expense',str(Fraction(cents,100))),('Estimated infrastructure payable',str(-Fraction(cents,100)))],{'basis':'explicit demo provision policy, ceil to USD cent','unroundedNumerator':str(raw.numerator),'unroundedDenominator':str(raw.denominator),'estimates':estimates,'cashMovement':False})
        s.save()
    finally:
        s.end();s.destroy()
    # Reopen through GnuCash before querying SQL or allowing desktop access.
    s=Session(uri,SessionOpenMode.SESSION_NORMAL_OPEN)
    try:
        root=s.book.get_root_account();rows=[];transactions={}
        for a in root.get_children():
            b=a.GetBalance();rows.append({'account':a.GetName(),'unit':a.GetCommodity().get_mnemonic(),'balance':str(Fraction(b.num(),b.denom()))})
            for sp in a.GetSplitList():
                t=sp.GetParent();key=t.GetNum()
                if key not in transactions:
                    assert t.GetImbalanceValue().num()==0
                    transactions[key]={'eventId':key,'description':t.GetDescription(),'unit':t.GetCurrency().get_mnemonic(),'metadata':json.loads(t.GetNotes()),'splits':[]}
                v=sp.GetValue();q=sp.GetAmount()
                transactions[key]['splits'].append({'account':a.GetName(),'valueNumerator':str(v.num()),'valueDenominator':str(v.denom()),'quantityNumerator':str(q.num()),'quantityDenominator':str(q.denom())})
        balances={r['account']:r['balance'] for r in rows}
        assert balances['Compute Credit available']=='1080' and balances['Compute Credit reserved']=='0'
        assert balances['Purchased service expense']=='100' and balances['Published service income']=='-180'
        assert balances['GPU Credit available']=='250' and balances['Funds pool cash - no activity']=='0'
        report={'schema':'biziops.gnucash-native-demo/v1','demoOnly':True,'nativeEngineReopened':True,'allTransactionsBalanced':True,'cashExchanged':False,'accounts':rows,'transactions':list(transactions.values()),'costEstimates':estimates,'productionCutover':False}
        output.write_text(json.dumps(report,indent=2)+'\n')
        print(json.dumps({'native_engine_reopened':True,'balanced_transactions':len(transactions),'credit_units':2,'cash_exchanged':False}))
    finally:
        s.end();s.destroy()


if __name__=='__main__':
    os.umask(0o077)
    p=argparse.ArgumentParser();g=p.add_mutually_exclusive_group(required=True);g.add_argument('--sqlite',type=Path);g.add_argument('--postgres-uri');p.add_argument('--report',type=Path,required=True);p.add_argument('--initialize-empty-local-postgres',action='store_true');a=p.parse_args()
    if a.sqlite:
        a.sqlite=a.sqlite.resolve()
        if a.report.resolve()==a.sqlite:raise SystemExit('book and report paths must differ')
        if a.sqlite.exists():raise SystemExit('refuse to overwrite an existing book')
        uri='sqlite3://'+str(a.sqlite)
    else:
        u=urlparse(a.postgres_uri)
        if u.scheme!='postgres' or not u.path.lstrip('/').startswith('biziops_gnucash_demo_') or u.password:
            raise SystemExit('only disposable demo database and external credential binding allowed')
        uri=a.postgres_uri
    if a.report.exists():raise SystemExit('refuse to overwrite an existing report')
    if a.initialize_empty_local_postgres and a.sqlite:raise SystemExit('PostgreSQL initialization cannot target SQLite')
    build(uri,a.report,a.initialize_empty_local_postgres)
