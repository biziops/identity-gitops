"""Optional local regression; native acceptance also runs this on a real engine host."""
import json
from pathlib import Path
import subprocess
import sys
from fractions import Fraction
import sqlite3
import pytest

pytest.importorskip('gnucash',reason='native GnuCash Python engine required')
ROOT=Path(__file__).resolve().parents[1]


def test_native_book_roundtrip_and_sql_history(tmp_path):
    book=tmp_path/'demo.gnucash';report=tmp_path/'report.json'
    cmd=[sys.executable,str(ROOT/'tools/gnucash/native_book.py'),'--sqlite',str(book),'--report',str(report)]
    subprocess.run(cmd,check=True,capture_output=True,text=True)
    d=json.loads(report.read_text());assert d['nativeEngineReopened'] and d['allTransactionsBalanced']
    with sqlite3.connect('file:'+str(book)+'?mode=ro',uri=True) as db:
        assert db.execute('select count(*) from transactions').fetchone()[0]==8
        for (guid,) in db.execute('select guid from transactions'):
            values=db.execute('select value_num,value_denom from splits where tx_guid=?',(guid,)).fetchall()
            assert sum(Fraction(n,v) for n,v in values)==0
    result=subprocess.run(cmd,capture_output=True,text=True)
    assert result.returncode!=0 and 'refuse to overwrite' in result.stderr
