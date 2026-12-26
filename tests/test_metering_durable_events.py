import hashlib
import json
import types
from pathlib import Path
import pytest
import yaml
ROOT = Path(__file__).resolve().parents[1]
lock = json.loads((ROOT / "tools/metering/collector.lock.json").read_text())
resources = yaml.safe_load_all((ROOT / "clusters/re8ch/metering-runtime.yaml").read_text())
source = next(d for d in resources if d["kind"] == "ConfigMap")["data"]["collector.py"]
assert hashlib.sha256(source.encode()).hexdigest() == lock["module_sha256"]
metering = types.ModuleType("supplier_metering")
exec(compile(source,lock["wheel"],"exec"),metering.__dict__)


def test_usage_replay_is_idempotent_and_conflicts_preserve_original(tmp_path):
    outbox = metering.Outbox(tmp_path / 'outbox.db')
    event = {'eventId': 'synthetic-event', 'quantity': 1}
    outbox.put(event)
    outbox.put(event)
    with pytest.raises(ValueError, match='idempotency conflict'):
        outbox.put({**event, 'quantity': 2})
    assert outbox.pending() == [('synthetic-event', event)]
    reopened = metering.Outbox(tmp_path / 'outbox.db')
    assert reopened.pending() == [('synthetic-event', event)]


def test_runtime_uses_owned_source_and_retained_persistent_storage():
    items = list(yaml.safe_load_all((ROOT / 'clusters/re8ch/metering-runtime.yaml').read_text()))
    cm = next(d for d in items if d['kind'] == 'ConfigMap')
    assert lock["repository"] == "biziops/bifurcate"
    assert not (ROOT / "tools/metering/collector.py").exists()
    deployment = next(d for d in items if d['kind'] == 'Deployment' and d['metadata']['name'] == 'birfucate-metering')
    meta = deployment["spec"]["template"]["metadata"]
    assert meta["annotations"]["checksum/collector"] == lock["module_sha256"]
    assert meta["labels"]["app.kubernetes.io/version"] == lock["version"]
    state = next(v for v in deployment['spec']['template']['spec']['volumes'] if v['name'] == 'state')
    assert 'emptyDir' not in state
    assert state['persistentVolumeClaim']['claimName'] == 'biziops-metering-state-v1'
    assert not any(v['name'] == 'usage-token' for v in deployment['spec']['template']['spec']['volumes'])


def test_resource_quota_is_exact_fact_without_invented_tenant_or_charge(tmp_path,monkeypatch):
    samples=[{'metric':{'namespace':'unattributed','resourcequota':'native','resource':'requests.memory','type':kind},
              'value':[1700000000,value]} for kind,value in [('hard','9007199254740993'),('used','9007199254740994')]]
    monkeypatch.setattr(metering,'prometheus_query',lambda *args:samples)
    box=metering.Outbox(tmp_path/'outbox.db')
    config={'resourceQuotaSink':{'enabled':True,'clusterRef':'fixture'},'prometheus':{'baseURL':'https://example.invalid','timeoutSeconds':1}}
    metering.collect_resource_quotas(config,box)
    metering.collect_resource_quotas(config,box)
    records=box.pending();assert len(records)==1
    event=records[0][1];assert event['kind']=='resource-quota-observation'
    assert event['body']['capacity']=='9007199254740993' and event['body']['used']=='9007199254740994'
    assert 'tenant' not in event['body'] and 'price' not in event['body']
    samples.pop()
    with pytest.raises(ValueError,match='incomplete'):
        metering.collect_resource_quotas(config,box)


def test_disabled_legacy_sink_cannot_starve_physical_observations(tmp_path,monkeypatch):
    box=metering.Outbox(tmp_path/'outbox.db')
    for index in range(150):box.put({'eventId':'legacy-'+str(index),'quantity':1})
    for index in range(299):
        box.put({'eventId':'physical-'+str(index),'kind':'resource-quota-observation','body':{'capacity':'1','used':'2'}})
    token=tmp_path/'token';token.write_text('fixture-collector-token');monkeypatch.setattr(metering,'USAGE_TOKEN_PATH',token)
    seen=[]
    class Response:
        status=201
        def __enter__(self):return self
        def __exit__(self,*args):return False
    def send(request,**kwargs):
        seen.append(request.full_url);return Response()
    monkeypatch.setattr(metering.urllib.request,'urlopen',send)
    metering.deliver({'occupancySink':{'enabled':False},'resourceQuotaSink':{'enabled':True,'url':'https://example.invalid/observations'}},box)
    assert seen==['https://example.invalid/observations']*299
    assert box.pending(kind='resource-quota-observation')==[]
    assert len(box.pending(limit=1000,kind='usage'))==150


def test_existing_physical_outbox_records_keep_their_delivery_channel(tmp_path):
    import sqlite3,json
    path=tmp_path/'old.db'
    event={'eventId':'retained-fact','kind':'resource-quota-observation','body':{'capacity':'1','used':'2'}}
    with sqlite3.connect(path) as db:
        db.execute('CREATE TABLE events(event_id TEXT PRIMARY KEY,event_json TEXT NOT NULL,created_at INTEGER NOT NULL,delivered_at INTEGER)')
        db.execute('INSERT INTO events VALUES(?,?,1,NULL)',(event['eventId'],json.dumps(event)))
    box=metering.Outbox(path)
    assert box.pending(kind='resource-quota-observation')==[(event['eventId'],event)]
    assert box.pending(kind='usage')==[]


def test_main_collection_cycle_queues_physical_facts_with_node_allocation_enabled(tmp_path,monkeypatch):
    samples=[{'metric':{'namespace':'exporter','exported_namespace':namespace,'cluster':'fixture','resourcequota':'quota','resource':'pods','type':kind},
              'value':[1700000000,value]} for namespace in ['customer-a','customer-b'] for kind,value in [('hard','2'),('used','1')]]
    monkeypatch.setattr(metering,'prometheus_query',lambda base,query,timeout:samples if query=='kube_resourcequota' else [])
    config={'resourceQuotaSink':{'enabled':True,'clusterRef':'fixture','namespaceLabel':'exported_namespace'},
        'prometheus':{'baseURL':'https://example.invalid','timeoutSeconds':1},
        'tenantLabels':{'tenant':'tenant','resource':'resource'},'meters':{},
        'nodeCostAllocation':{'enabled':True,'hourlyCostQuery':'cost','weightQuery':'weights','resources':[]}}
    box=metering.Outbox(tmp_path/'outbox.db');metering.collect_once(config,box,1700000000,1700000060)
    facts=[event['body'] for _,event in box.pending(kind='resource-quota-observation')]
    assert {event['resource'] for event in facts}=={'k8s://fixture/namespaces/'+namespace+'/resourcequotas/quota' for namespace in ['customer-a','customer-b']}
    samples[0]['metric']['cluster']='foreign'
    with pytest.raises(ValueError,match='cluster mismatch'):
        metering.collect_once(config,box,1700000060,1700000120)


def test_occupancy_replay_memory_budget():
    docs = list(yaml.safe_load_all((ROOT / "clusters/re8ch/metering-runtime.yaml").read_text()))
    config = next(d["data"]["config.json"] for d in docs if "collector.py" in d.get("data", {}))
    sink = json.loads(config)["occupancySink"]
    assert 0 < sink["batchSize"] * sink["maxBatchesPerCycle"] <= 1000
    template = next(d["spec"]["template"] for d in docs if d["kind"] == "Deployment"
                    and d["metadata"]["name"] == "birfucate-metering")
    assert template["metadata"]["annotations"]["checksum/config"] == hashlib.sha256(config.encode()).hexdigest()


def test_outbox_retention_fits_the_state_volume():
    # Observed on the 1Gi volume in 2026-12: delivered events add about 200 MiB a day.
    # Pruning rewrites pages through the WAL, so keep half of the volume free.
    daily_mib = 200
    docs = [d for d in yaml.safe_load_all((ROOT / "clusters/re8ch/metering-runtime.yaml").read_text()) if d]
    outbox = json.loads(next(d["data"]["config.json"] for d in docs if "collector.py" in d.get("data", {})))["outbox"]
    bootstrap = [d for d in yaml.safe_load_all((ROOT / "bootstrap/metering-state.yaml").read_text()) if d]
    sizes = {d["spec"]["resources"]["requests"]["storage"] for d in docs + bootstrap
             if d["kind"] == "PersistentVolumeClaim" and d["metadata"]["name"] == "biziops-metering-state-v1"}
    assert sizes == {outbox["size"]}
    volume_mib = int(outbox["size"].removesuffix("Gi")) * 1024
    assert outbox["retentionDays"] >= 1
    assert outbox["retentionDays"] * daily_mib <= volume_mib / 2
