import json
from pathlib import Path
import sys
from unittest.mock import Mock

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'operations/billing-acceptance'))
import eighti_receipt as receipt
import render_eighti


@pytest.fixture
def pair(monkeypatch):
    rows = [dict(service=s, operation='op'+str(i), subscription='sub'+str(i), payer='re8ch',
                 tenant='8iops', provider='8iops', wallet='private-wallet', binding='binding'+str(i),
                 meter='successful_calls', quantity=1, start='start', end='end', request='req'+str(i),
                 issuer='https://tools.service.re8ch.com/invocation')
            for i, s in enumerate(sorted(receipt.SERVICES))]
    monkeypatch.setattr(receipt, 'EXPIRES', 300)
    monkeypatch.setattr(receipt.time, 'time', lambda: 100)
    monkeypatch.setattr(receipt, 'APPROVED', {r['service']: receipt.digest(r) for r in rows})
    monkeypatch.setattr(receipt, 'PAYLOAD', Mock())
    monkeypatch.setattr(receipt, 'TOKEN', Mock())
    receipt.PAYLOAD.read_bytes.return_value = json.dumps(rows)
    receipt.TOKEN.read_text.return_value = 'test-identity'
    monkeypatch.setattr(receipt.http.client, 'HTTPSConnection', Mock())
    return rows


def test_disabled_without_approval(monkeypatch):
    assert receipt.APPROVED == {}
    assert receipt.EXPIRES == 0
    monkeypatch.setattr(render_eighti, 'snapshot', Mock())
    with pytest.raises(ValueError):
        render_eighti.render()
    render_eighti.snapshot.assert_not_called()
    monkeypatch.setattr(receipt, 'TOKEN', Mock())
    with pytest.raises(ValueError):
        receipt.deliver_pair()
    receipt.TOKEN.read_text.assert_not_called()


def test_no_partial_pair_or_expired_approval(pair, monkeypatch):
    for rows in [pair[:1], pair + pair[:1], [pair[0], pair[0]]]:
        with pytest.raises(ValueError):
            receipt.authorize(rows)
    for key in ('subscription', 'wallet', 'operation', 'binding', 'request', 'tenant', 'payer', 'quantity'):
        receipt.PAYLOAD.read_bytes.return_value = json.dumps([pair[0], dict(pair[1], **{key: 'changed'})])
        with pytest.raises(ValueError):
            receipt.deliver_pair()
    monkeypatch.setattr(receipt, 'EXPIRES', 99)
    with pytest.raises(ValueError):
        receipt.deliver_pair()
    receipt.TOKEN.read_text.assert_not_called()
    receipt.http.client.HTTPSConnection.assert_not_called()


def test_only_two_idempotent_slots_over_https(pair):
    client = receipt.http.client.HTTPSConnection
    connection = client.return_value
    response = connection.getresponse.return_value
    response.status = 403
    with pytest.raises(RuntimeError):
        receipt.deliver_pair()
    response.status = 202
    response.read.return_value = '{}'
    with pytest.raises(RuntimeError):
        receipt.deliver_pair()
    def reply(_):
        event = json.loads(connection.request.call_args.args[2])
        return json.dumps(dict(event, account_id=event['wallet_id'], settlement_error='insufficient'))
    response.read.side_effect = reply
    receipt.deliver_pair()
    receipt.deliver_pair()
    assert all(c.args == ('api.re8ch.com',) for c in client.call_args_list)
    calls = connection.request.call_args_list
    assert all(c.args[:2] == ('POST', '/payment/v1/internal/credits/usage-events') for c in calls)
    assert calls[-2:] == calls[-4:-2]
    events = [json.loads(c.args[2]) for c in calls]
    assert {e['event_id'] for e in events} == {'re8ch:8i-read-acceptance-v1:'+s for s in receipt.SERVICES}
    assert all(e['quantity'] == '1' and e['wallet_id'] == 'private-wallet' for e in events)


def test_one_shot_keeps_private_records_and_token_out_of_release(pair, monkeypatch):
    monkeypatch.setattr(render_eighti, 'snapshot', lambda: pair)
    job = render_eighti.render()
    pod = job['spec']['template']['spec']
    assert job['spec']['backoffLimit'] == 0 and pod['restartPolicy'] == 'Never'
    assert pod['serviceAccountName'] == 'birfucate-metering'
    assert not pod['automountServiceAccountToken']
    assert pod['volumes'][0]['projected']['sources'][0]['serviceAccountToken']['audience'] == 're8ch-usage'
    for forbidden in ('persistentVolumeClaim', 'private-wallet', 'test-identity', 'op0', 'sub0'):
        assert forbidden not in json.dumps(job)
    with pytest.raises(ValueError):
        pair.pop()
        render_eighti.render()
