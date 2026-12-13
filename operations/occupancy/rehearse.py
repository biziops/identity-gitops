"""Pipe python3 operations/occupancy/rehearse.py into the operator's python3 stdin."""
from pathlib import Path
if __name__ == "__main__" and __file__ != "<stdin>":
    root=Path(__file__).resolve().parent
    print((root/"audit.py").read_text().split("rows=subprocess")[0])
    print("migration="+repr((root.parents[1]/"sql/085_bifurcate_occupancy.sql").read_text().strip()))
    print(Path(__file__).read_text().split("# remote payload\n",1)[1])
    raise SystemExit
# remote payload
import subprocess
data=subprocess.check_output(['sudo','k3s','kubectl','-n','observability-ai','exec','-i','deploy/birfucate-metering','--','python3','-I','-'],input=reader,text=True)
sql=migration.removesuffix('commit;')+"""
insert into bifurcate_metering.occupancy_sources values ('platform-bifurcate','re8ch');
create temp table raw_events(encoded text,ack int);
copy raw_events from stdin;
"""+data+r"""\.
create temp table groups as select jsonb_agg(convert_from(decode(encoded,'base64'),'UTF8')::jsonb) events
from (select *, (row_number() over ()-1)/100 part from raw_events) s group by part;
grant select on groups to payment_app_rw;
set local role payment_app_rw;
select sum(jsonb_array_length(payment_api.bifurcate_occupancy_observe(events,'platform-bifurcate')->'accepted')) from groups;
select sum(jsonb_array_length(payment_api.bifurcate_occupancy_observe(events,'platform-bifurcate')->'accepted')) from groups;
do $$
declare e jsonb;
begin
 select events->0 into e from groups limit 1;
 begin
  perform payment_api.bifurcate_occupancy_observe(jsonb_build_array(e||'{"regionRef":"changed"}'::jsonb),'platform-bifurcate');
  raise exception 'accepted conflicting replay';
 exception when unique_violation then null; end;
 begin
  perform payment_api.bifurcate_occupancy_observe(jsonb_build_array(e||'{"tenantRef":"other"}'::jsonb),'platform-bifurcate');
  raise exception 'accepted cross tenant';
 exception when invalid_parameter_value then null; end;
end $$;
reset role;
select classification,count(*) from bifurcate_metering.occupancy_reconciliation group by 1;
rollback;
"""
subprocess.run(['sudo','-u','postgres','psql','-Xq','-v','ON_ERROR_STOP=1','-d','re8ch_billing'],input=sql,text=True,check=True)
