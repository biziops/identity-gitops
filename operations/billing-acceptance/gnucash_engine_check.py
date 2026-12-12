"""Native-engine read-back/export on an isolated, private PostgreSQL snapshot."""
import argparse
from fractions import Fraction
import json
import os
from pathlib import Path
import re
from gnucash import Session,SessionOpenMode


def verify(session,expected):
    accounts={a.GetGUID().to_string():a for a in session.book.get_root_account().get_descendants()}
    observed=0
    for p in expected['positions']:
        a=accounts.get(p['guid'])
        if a is None:raise ValueError('native snapshot is missing an account')
        n=a.GetBalance()
        quantity=Fraction(n.num(),n.denom())
        if -quantity*p['fraction']!=int(p['atoms']):raise ValueError('native engine balance mismatch')
        observed+=1
    transactions={sp.GetParent().GetGUID().to_string():sp.GetParent() for a in accounts.values() for sp in a.GetSplitList()}
    if len(transactions)!=expected['transactions']:raise ValueError('native transaction inventory mismatch')
    for t in transactions.values():
        if t.GetImbalanceValue().num()!=0:raise ValueError('native transaction imbalance')
    return observed


if __name__=='__main__':
    os.umask(0o077);a=argparse.ArgumentParser();a.add_argument('--database',required=True);a.add_argument('--expected',type=Path,required=True);a.add_argument('--xml',type=Path,required=True);p=a.parse_args()
    if not re.fullmatch(r'biziops_gnucash_snapshot_[a-zA-Z0-9_]+',p.database) or p.xml.exists():raise SystemExit('isolated snapshot and new output required')
    expected=json.loads(p.expected.read_text());source=Session('postgres://postgres@/'+p.database,SessionOpenMode.SESSION_NORMAL_OPEN)
    target=None
    try:
        count=verify(source,expected)
        target=Session('xml://'+str(p.xml.resolve()),SessionOpenMode.SESSION_NEW_STORE)
        source.swap_data(target)
        root=target.book.get_root_account()
        root.SetDescription(root.GetDescription()+' [private verified snapshot]')
        target.save()
        if not p.xml.is_file():raise ValueError('native XML was not written')
    finally:
        if target:target.end();target.destroy()
        source.end();source.destroy()
    session=Session('xml://'+str(p.xml.resolve()),SessionOpenMode.SESSION_NORMAL_OPEN)
    try:verify(session,expected)
    finally:session.end();session.destroy()
    print(json.dumps({'native_engine_reopened':True,'balances_match':True,'xml_roundtrip_verified':True,'accounts_checked':count,'private_data_published':False}))
