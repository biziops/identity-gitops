import importlib.util
import json
from pathlib import Path
from unittest.mock import Mock

import pytest

source = Path(__file__).resolve().parents[1] / 'operations/billing-acceptance/eighti_receipt.py'
spec = importlib.util.spec_from_file_location('receipt', source)
receipt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(receipt)


@pytest.mark.parametrize('service', sorted(receipt.SERVICES))
def test_exact_sponsorship(monkeypatch, service):
    row = dict(service=service, operation='operation', subscription='sub', payer='re8ch',
               tenant='8iops', provider='8iops', wallet='org-wallet', binding='binding',
               meter='successful_calls', quantity=1, start='start', end='end')
    monkeypatch.setattr(receipt, 'snapshot', lambda *args: row)
    client = Mock()
    monkeypatch.setattr(receipt.http.client, 'HTTPSConnection', client)
    send = lambda: receipt.deliver('operation', 'sub', 'fixture')
    with pytest.raises(ValueError):
        send()
    monkeypatch.setattr(receipt, 'APPROVED', {service: receipt.digest(row)})
    for key in ('tenant', 'subscription', 'binding', 'operation', 'wallet', 'quantity', 'payer'):
        original, row[key] = row[key], 'changed'
        with pytest.raises(ValueError):
            send()
        row[key] = original
    client.assert_not_called()
    response = client.return_value.getresponse.return_value
    response.status = 403
    with pytest.raises(RuntimeError):
        send()
    response.status = 202
    event = json.loads(client.return_value.request.call_args.args[2])
    response.read.return_value = json.dumps(dict(event, account_id='org-wallet', settlement_error='insufficient'))
    assert send()['settlement_error'] == 'insufficient'
    assert json.loads(client.return_value.request.call_args.args[2]) == event
    assert event['wallet_id'] == 'org-wallet' and event['quantity'] == '1'
    response.read.return_value = '{}'
    with pytest.raises(RuntimeError):
        send()
