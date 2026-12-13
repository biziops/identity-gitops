"""Run on the Re8ch operator. Read only the queue and compare IDs inside one rolled-back transaction."""
import subprocess
import sys

reader = """import sqlite3,json
db=sqlite3.connect("file:/var/lib/birfucate/outbox.db?mode=ro",uri=True)
for key,doc,ack in db.execute("select event_id,event_json,delivered_at from events where kind='usage'"):
    import base64
    print(base64.b64encode(doc.encode()).decode(),int(ack is not None),sep='\\t')
"""
rows=subprocess.check_output(['sudo','k3s','kubectl','-n','observability-ai','exec','-i','deploy/birfucate-metering','--','python3','-I','-'],input=reader,text=True)
sql="""begin;
create temp table raw_events (encoded text,ack int);
copy raw_events from stdin;
""" + rows + r"""\.
create temp table src as select doc->>'eventId' id,doc,ack from
(select convert_from(decode(encoded,'base64'),'UTF8')::jsonb doc,ack from raw_events) s;
create unique index on src(id);
analyze src;
select ack,count(*),count(r.event_id) legacy,count(u.event_id) rated_source,count(m.event_id) measurement,
count(ch.event_id) charged,count(o.event_id) quota_snapshot
from src s left join tenant_runtime.received_usage r on r.event_id=s.id
left join billing.usage_events u on u.event_id=s.id
left join bifurcate_metering.measurements m on m.event_id=s.id
left join billing.usage_charges ch on ch.event_id=s.id
left join bifurcate_metering.resource_quota_observations o on o.event_id=s.id group by ack;
"""
if '--after' in sys.argv:
    sql += """select ack,count(*),count(f.event_id) retained,count(*) filter(where f.evidence=s.doc) identical
    from src s left join bifurcate_metering.occupancy_observations f on f.event_id=s.id group by ack;
    select classification,count(*) from bifurcate_metering.occupancy_reconciliation group by 1;"""
subprocess.run(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-d','re8ch_billing'],input=sql+'rollback;',text=True,check=True)
