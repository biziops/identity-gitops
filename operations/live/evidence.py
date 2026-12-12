"""Private customer state. Only operator assertions and authenticated receipts enter PG."""
import json
import subprocess

DATABASE = dict(identity='re8ch_identity', preferences='re8ch_identity',
                billing='re8ch_billing', bifurcate='re8ch_billing')


def query(component, stmt):
    p = subprocess.run(['runuser','-u','postgres','--','psql','-XqAt','-v','ON_ERROR_STOP=1',
                        '-d',DATABASE[component]],input=stmt,text=True,capture_output=True,timeout=30)
    if p.returncode:
        raise RuntimeError('customer evidence transaction failed')
    return p.stdout.strip()


def bootstrap(component):
    query(component, """
    begin;
    set local lock_timeout='3s';
    create schema if not exists hotcheck;
    revoke all on schema hotcheck from public;
    create table if not exists hotcheck.events (
      sequence bigint generated always as identity primary key,
      component text not null,
      observed_at timestamptz not null default clock_timestamp(),
      outcome text not null,
      document jsonb not null check(jsonb_typeof(document)='object')
    );
    create index if not exists events_component on hotcheck.events(component, sequence desc);
    revoke all on hotcheck.events from public;
    commit;
    """)


def load(component):
    db = DATABASE[component]
    raw = query(component, f"select document from hotcheck.events where component='{component}' order by sequence desc limit 1")
    return json.loads(raw) if raw else {}


def save(component, doc):
    if component not in DATABASE or doc['outcome'] not in (
            'accepted','pending','restored','failed','rejected','checking','recovery_failed'):
        raise ValueError('unknown evidence')
    encoded = json.dumps(doc,allow_nan=False,separators=(',',':')).encode().hex()
    query(component, f"""insert into hotcheck.events(component,outcome,document)
       values ('{component}','{doc["outcome"]}',convert_from(decode('{encoded}','hex'),'UTF8')::jsonb)""")
