"""Ordinary-session tests of native books, pools and internal FX. No cash."""
import datetime as dt
import fcntl
import hashlib
import json
from pathlib import Path
import re
import uuid

import ledger
import evidence
import runner
from native_fixture import request

require = runner.ensure
A, B = 'HC_FXA', 'HC_FXB'
GUARD = """
do $$begin
 perform pg_advisory_xact_lock(hashtextextended('native-fx-check',0));
 if to_regclass('biziops_hot_ledger.fx_units') is null then
  if exists(select from billing.credit_units where unit in ('HC_FXA','HC_FXB')) then
   raise exception 'reserved units unavailable';
  end if;
  create table biziops_hot_ledger.fx_units(unit text primary key references billing.credit_units);
  insert into billing.credit_units(unit,minor_scale,active) values ('HC_FXA',0,false),('HC_FXB',0,false);
  insert into biziops_hot_ledger.fx_units values('HC_FXA'),('HC_FXB');
  alter table billing.credit_units add constraint fx_check_disabled
   check(unit not in ('HC_FXA','HC_FXB') or not active) not valid;
  alter table billing.credit_exchange_quotes add constraint fx_check_isolated
   check((from_unit in ('HC_FXA','HC_FXB'))=(to_unit in ('HC_FXA','HC_FXB'))) not valid;
  insert into billing.accounts(owner_kind,owner_ref,unit) select 'system','issuance',unit from biziops_hot_ledger.fx_units;
 end if;
 if (select count(*) from billing.credit_units where not active and unit in ('HC_FXA','HC_FXB'))<>2
  or (select count(*) from pg_constraint where
   (conrelid,conname) in (('billing.credit_units'::regclass,'fx_check_disabled'),
   ('billing.credit_exchange_quotes'::regclass,'fx_check_isolated')))<>2
 then raise exception 'unverified FX test custody'; end if;
end$$;
"""


def retire():
    # Recover abandoned runs only within the two permanently disabled units.
    return ledger._query(ledger.BILLING, GUARD + """
    do $$declare a record; issuer uuid; begin
     for a in select id,unit,billing.gnc_balance(id) n from billing.accounts
       where unit in ('HC_FXA','HC_FXB') and owner_ref<>'issuance' for update loop
      if a.n=0 then continue; end if;
      select id into strict issuer from billing.accounts where owner_kind='system' and owner_ref='issuance' and unit=a.unit;
      perform billing.gnc_post('adjustment','hot-fx:retire:'||a.id,a.id,issuer,a.n);
     end loop;
     if exists(select from billing.accounts where unit in ('HC_FXA','HC_FXB') and billing.gnc_balance(id)<>0)
       then raise exception 'open FX position'; end if;
    end$$;
    select to_json(true);
    """,write=True)


def fund(user, org):
    require(re.fullmatch('[a-z0-9][a-z0-9-]{0,62}',org), 'unexpected org')
    require(ledger._query(ledger.IDENTITY, f"""
        select to_json(count(*)=1) from auth.users u join core.organizations o on o.personal_owner_id=u.id
        where u.id='{uuid.UUID(user)}' and o.kind='personal' and o.tenant_ref='{org}'
        and u.role='authenticated' and not coalesce(u.is_super_admin,false)
        and u.email ~ '^biziops-222-[0-9a-f]{{32}}@example[.]invalid$'
        and u.created_at>now()-interval '20 minutes' and u.deleted_at is null;
    """), 'not a fresh test owner')
    return ledger._query(ledger.BILLING, GUARD + f"""
    do $$declare a record; wallet uuid; begin
      for a in select id,unit from billing.accounts where owner_kind='system' and owner_ref='issuance'
         and unit in ('HC_FXA','HC_FXB') loop
        insert into billing.accounts(owner_kind,owner_ref,unit) values ('organization','{org}',a.unit)
         returning id into wallet;
        perform billing.gnc_post('adjustment','hot-fx:fund:'||wallet,a.id,wallet,100);
      end loop;
    end$$;
    select json_object_agg(unit,id) from billing.accounts where owner_kind='organization'
     and owner_ref='{org}' and unit in ('HC_FXA','HC_FXB');
    """,write=True)


def exercise(ctx, base):
    seen = set()
    def rpc(name, denied=False, **args):
        who = 'Foreign' if denied else 'Consumer'
        status, row = request('POST',base+'/rpc/'+name,args,
                              {'Authorization':'Bearer '+ctx[who],'Origin':'https://catalog.re8ch.com'})
        if denied:
            require(status==403 and row.get('code')=='42501',name+' missing isolation')
        else:
            require(status==200, f"{name} {status} {row.get('code') if isinstance(row,dict) else ''}")
            seen.add(name)
        return row

    contexts = rpc('my_tenant_runtime_contexts')
    org, = [x['tenant_ref'] for x in contexts if x['is_active'] and x['tenant_kind']=='personal']
    book = rpc('billing_wallets')
    require(book['context']['activeTenantRef']==org and 'services' in book, 'catalog context')
    uid=book['context']['userId']
    require(any(w['id']==ctx['ConsumerWallet'] and w['ownerRef']==uid for w in book['wallets']), 'customer scope')
    now=dt.datetime.now(dt.timezone.utc)
    require(isinstance(rpc('bifurcate_resource_quotas')['items'],list),'quota')
    usage=rpc('bifurcate_resource_usage',p_start=(now-dt.timedelta(hours=1)).isoformat(),p_end=now.isoformat())
    require(all(item['tenant_ref']==org for item in usage['items']),'usage scope')
    rpc('credit_wallet_ensure',True,p_owner_kind='organization',p_owner_ref=org,p_unit='CREDITS')
    wallet=rpc('credit_wallet_ensure',p_owner_kind='organization',p_owner_ref=org,p_unit='CREDITS')
    require(wallet['owner_ref']==org and int(wallet['balance'])==0,'new wallet')
    wallets=fund(uid,org)
    a,b=wallets[A],wallets[B]
    rpc('credit_wallet_read',True,p_wallet=a)
    rpc('my_journal',True,wallet_id=a)
    require({a,b} <= {x['id'] for x in rpc('billing_wallets')['wallets']}, 'missing organization')
    run=ctx['Run']
    pool=rpc('funds_pool_create',p_owner_account=a,p_name=run)['id']
    rpc('funds_pool_read',True,p_pool=pool)
    for _ in range(2):
        rpc('funds_pool_deposit',p_pool=pool,p_wallet=b,p_amount=40,p_key=run+'deposit')
    require(int(rpc('credit_wallet_read',p_wallet=b)['balance'])==60,'duplicate deposit')
    quote=rpc('credit_exchange_quote',p_pool=pool,p_from=A,p_to=B,p_numerator=3,p_denominator=2,
              p_expires=(now+dt.timedelta(minutes=10)).isoformat())['id']
    args=dict(p_quote=quote,p_from_account=a,p_to_account=b,p_amount=7,p_key=run+'trade')
    rpc('credit_exchange_execute',True,**args)
    for _ in range(2):
        trade=rpc('credit_exchange_execute',**args)
        require(int(trade['amount_out'])==10,'exchange rounding')
    totals=rpc('funds_pool_read',p_pool=pool)
    require(totals['balanced'] and not totals['external_cash_exchange_enabled'] and
            {x['unit']:int(x['balance_atoms']) for x in totals['accounts']}=={A:7,B:30},'pool balances')
    for w,amount in [(a,7),(b,30)]:
        for _ in range(2):
            rpc('funds_pool_withdraw',p_pool=pool,p_wallet=w,p_amount=amount,p_key=run+w)
        require(int(rpc('credit_wallet_read',p_wallet=w)['balance'])==100,'wallet balance')
        require(rpc('credit_reconcile',p_wallet=w)['balanced'],'unbalanced wallet')
        require(int(rpc('my_journal',wallet_id=w)['count'])>=3,'journal')
    final=rpc('funds_pool_read',p_pool=pool)
    require(final['balanced'] and all(int(x['balance_atoms'])==0 for x in final['accounts']),'pool open')
    return sorted(seen)


def main():
    profile=json.loads((runner.CUSTOMER/'profile.json').read_text())
    base=(runner.CUSTOMER/'identity-rest.url').read_text().strip()
    require(base.startswith('https://') and base.endswith('/rest/v1'),'invalid customer endpoint')
    with (runner.STATE/'financial.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        runner.require_grant('billing')
        evidence.DATABASE['native_treasury']=ledger.BILLING
        doc=dict(outcome='pending',sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),reuse=[])
        evidence.save('native_treasury',doc)
        try:
            retire()
            with runner.finance('billing',profile,base) as ctx:
                try:
                    doc['rpc']=exercise(ctx,base)
                finally:
                    require(retire(),'FX cleanup')
            runner.require_grant('billing')
        except BaseException:
            evidence.save('native_treasury',dict(doc,outcome='failed'))
            raise
        evidence.save('native_treasury',dict(doc,outcome='accepted',cleaned=True))
        print('accepted organization books, internal FX, pools and usage')


if __name__=='__main__':
    main()
