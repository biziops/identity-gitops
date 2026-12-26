"""Private metadata snapshot on the management host. Never push to a public remote."""
import contextlib
import json
import os
from pathlib import Path
import re
import subprocess
import urllib.request

ROOT = Path.home() / ".local/share/biziops-schema"
TARGETS = {
    "identity": "api core credits audit biziops_prefs biziops_billing_projection native_ledger",
    "billing": "payment payment_api commerce commerce_api billing bifurcate bifurcate_api bifurcate_metering native_ledger invocation_api eighti tenant_runtime",
}
SQL = """
with scopes as (select oid,nspname from pg_namespace where nspname=any(string_to_array('%s',' '))),
objects as (
 select n.nspname, 'routine' kind, p.oid::regprocedure::text key,
 pg_get_functiondef(p.oid) body from pg_proc p join scopes n on p.pronamespace=n.oid where p.prokind in ('f','p')
 union all
 select n.nspname,'relation',c.relname,json_build_object('kind',c.relkind,
 'columns',(select json_agg(json_build_array(attname,format_type(atttypid,atttypmod),attnotnull,attidentity,attgenerated,pg_get_expr(d.adbin,d.adrelid)) order by attnum)
 from pg_attribute a left join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum where attrelid=c.oid and attnum>0 and not attisdropped),
 'constraints',(select json_agg(pg_get_constraintdef(oid) order by conname) from pg_constraint where conrelid=c.oid),
 'indexes',(select json_agg(pg_get_indexdef(indexrelid) order by indexrelid::regclass::text) from pg_index where indrelid=c.oid),
 'view',case when c.relkind in ('v','m') then pg_get_viewdef(c.oid) end)::text
 from pg_class c join scopes n on c.relnamespace=n.oid where relkind in ('r','v','m','p')
)
select current_database() db,pg_is_in_recovery() replica,
 (select count(*) from scopes) coverage,json_agg(objects order by nspname,kind,key) entries from objects
"""

@contextlib.contextmanager
def channel(target, component="meta", port=8080):
    ns = "supabase-" + target
    with subprocess.Popen(["kubectl", "--context", "r640-k3s-ssh", "-n", ns,
                           "port-forward", "--address=127.0.0.1", "--pod-running-timeout=15s",
                           "deployment/"+ns+"-"+component, ":"+str(port)],
                          stdout=subprocess.PIPE, text=True) as proc:
        try:
            match = re.match(r"Forwarding from 127\.0\.0\.1:(\d+)", proc.stdout.readline())
            if not match:
                raise RuntimeError("forward unavailable")
            yield "http://127.0.0.1:" + match[1]
        finally:
            proc.terminate()

def query(target, sql):
    with channel(target) as base:
        request = urllib.request.Request(base+"/query", json.dumps({"query": sql}).encode(),
                                         {"Content-Type": "application/json"})
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=45) as res:
            return json.load(res)

def collect(target):
    schemas = TARGETS[target]
    row, = query(target, SQL % schemas)
    if (row["db"] != "re8ch_"+target or row["replica"] or not row["entries"]
            or row["coverage"] != len(schemas.split())):
        raise ValueError("incomplete or wrong primary")
    for obj in row["entries"]:
        if obj["kind"] == "relation":
            obj["body"] = json.loads(obj["body"])
        else:
            obj["body"] = obj["body"].splitlines()
    print(row["db"], len(row["entries"]), "objects")
    return json.dumps(row, ensure_ascii=False, indent=2, sort_keys=True)+"\n"

def main():
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, exist_ok=True)
    if ROOT.is_symlink() or ROOT.stat().st_mode & 0o077:
        raise PermissionError("private directory required")
    def git(*args):
        return subprocess.check_output(["git","-C",str(ROOT),*args],text=True)
    if not (ROOT/".git").exists():
        git("init","-q")
    if git("remote").strip() or Path(git("rev-parse","--show-toplevel").strip()) != ROOT.resolve():
        raise RuntimeError("expected local-only repository")
    data = {target+".json":collect(target) for target in TARGETS}
    for filename, content in data.items():
        tmp = ROOT/(filename+".tmp")
        tmp.write_text(content)
        tmp.replace(ROOT/filename)
    git("add","--",*data)
    if git("diff","--cached","--name-only","--",*data):
        git("commit","-S","-m","Refresh application schema and routine definitions","--",*data)
    print(git("rev-parse","HEAD").strip())

if __name__ == "__main__":
    main()
