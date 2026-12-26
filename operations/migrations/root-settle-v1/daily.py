"""R640 supplier job. The same transaction imports and pays each new closed day."""
import base64
from datetime import date, datetime, timedelta, timezone
import json
from pathlib import Path
import subprocess
import sys

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here))
from service_cost import run

db = ['sudo', '-nu', 'postgres', '/usr/bin/psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-d', 're8ch_billing']
tz = timezone(timedelta(hours=8))


def query(sql):
    return subprocess.check_output(db, input=sql, text=True).strip()


def main(mode):
    if mode not in ('preview', 'apply'):
        raise ValueError('expected preview or apply')
    mapping = json.loads(query("""
      select report->'mapping' from bifurcate_metering.service_cost_days
      where source_ref='platform-bifurcate' and starts='2026-12-24 16:00Z'
      and encode(sha256(convert_to(report::text,'UTF8')),'hex')=
      'e29f696423e784acd414c13fbf5ae146c13eec337b925a2a6a368ed644431e2e';"""))
    if mapping['hours'] != 24:
        raise ValueError('expected full day')
    if mode == 'preview':
        sample = run('2026-12-25T00:00:00+08:00', 'qianwen-ops', 're8ch-node-costs',
                     mapping, collect_only=True)
        print('Probe complete', sample['hours'], len(sample['services']), sample['pool'])
        return
    closed = set(query("""select (starts at time zone 'Asia/Shanghai')::date
                           from billing.root_cost_receipts;""").splitlines())
    day = date(2026, 12, 26)
    while day < datetime.now(tz).date():
        if day.isoformat() not in closed:
            start = day.isoformat() + 'T00:00:00+08:00'
            report = run(start, 'qianwen-ops', 're8ch-node-costs', mapping, collect_only=True)
            payload = base64.b64encode(json.dumps(report).encode()).decode()
            query(f"""
              begin isolation level serializable;
              set local role re8ch_billing_owner;
              set local search_path=pg_catalog,pg_temp;
              set local lock_timeout='3s';
              set local statement_timeout='30s';
              create temp table approved_root(starts timestamptz primary key,digest text) on commit drop;
              with imported as (
                insert into bifurcate_metering.service_cost_days(source_ref,starts,report)
                values ('platform-bifurcate','{start}',convert_from(decode('{payload}','base64'),'UTF8')::jsonb)
                returning starts,report)
              insert into approved_root select starts,encode(sha256(convert_to(report::text,'UTF8')),'hex') from imported;
              {(here / 'settle.sql').read_text()}
              commit;
            """)
            print('Settled', start)
        day += timedelta(days=1)
    print('Complete through', day - timedelta(days=1))


if __name__ == '__main__':
    main(sys.argv[1])
