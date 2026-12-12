import importlib.util
from pathlib import Path
import pytest
import yaml
ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('supplier_metering', ROOT / 'tools/metering/collector.py')
metering = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metering)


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
    assert cm['data']['collector.py'] == (ROOT / 'tools/metering/collector.py').read_text()
    deployment = next(d for d in items if d['kind'] == 'Deployment' and d['metadata']['name'] == 'birfucate-metering')
    state = next(v for v in deployment['spec']['template']['spec']['volumes'] if v['name'] == 'state')
    assert 'emptyDir' not in state
    assert state['persistentVolumeClaim']['claimName'] == 'biziops-metering-state-v1'
    assert not any(v['name'] == 'usage-token' for v in deployment['spec']['template']['spec']['volumes'])


def test_resource_quota_is_exact_fact_without_invented_tenant_or_charge(tmp_path,monkeypatch):
    samples=[{'metric':{'namespace':'unattributed','resourcequota':'native','resource':'requests.memory','type':kind},
              'value':[1700000000,value]} for kind,value in [('hard','9007199254740993'),('used','9007199254740994')]]
    monkeypatch.setattr(metering,'prometheus_query',lambda *args:samples)
    box=metering.Outbox(tmp_path/'outbox.db')
    config={'resourceQuotaSink':{'enabled':True},'prometheus':{'baseURL':'https://example.invalid','timeoutSeconds':1}}
    metering.collect_resource_quotas(config,box)
    metering.collect_resource_quotas(config,box)
    records=box.pending();assert len(records)==1
    event=records[0][1];assert event['kind']=='resource-quota-observation'
    assert event['body']['capacity']=='9007199254740993' and event['body']['used']=='9007199254740994'
    assert 'tenant' not in event['body'] and 'price' not in event['body']
    samples.pop()
    with pytest.raises(ValueError,match='incomplete'):
        metering.collect_resource_quotas(config,box)
