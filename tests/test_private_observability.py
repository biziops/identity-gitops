import importlib.util
import json
import os
from pathlib import Path
import subprocess
import threading
import urllib.error
import urllib.request

import pytest
import yaml

BASE = Path(__file__).resolve().parents[1] / 'operations' / 'observability'
spec = importlib.util.spec_from_file_location('operator_metrics', BASE / 'metrics.py')
metrics = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metrics)


def test_private_read_only_projection(monkeypatch, tmp_path):
    def query(argv, **kwargs):
        sql = kwargs['input'].lower()
        assert 'begin read only' in sql and 'limit 1' in sql and 'select *' not in sql
        assert 'receipt' not in sql and '-XqAtw' in argv
        if "component='billing'" in sql:
            raise subprocess.TimeoutExpired('sensitive-value', 4)
        if "component='preferences'" in sql:
            return subprocess.CompletedProcess(argv, 0, '["pending",12,null]')
        if "component='identity'" in sql:
            return subprocess.CompletedProcess(argv, 0, '["restored",11,"235"]')
        return subprocess.CompletedProcess(argv, 0, '["recovery_failed",13,null]')
    monkeypatch.setattr(metrics.subprocess, 'run', query)
    snapshot = tmp_path / 'current'
    metrics.write_snapshot(snapshot)
    assert snapshot.stat().st_mode & 0o777 == 0o640
    data = json.loads(snapshot.read_text())
    assert data['billing'] == {'read_success': 0}
    assert data['identity']['restored'] == data['identity']['accepted'] == 1
    assert data['preferences']['pending'] == 1
    assert data['bifurcate']['accepted'] == 0
    assert data['identity']['duration_seconds'] == 0.235
    data['identity']['unexpected'] = 'sensitive-value'
    data['other'] = {'read_success': 1}
    snapshot.write_text(json.dumps(data))
    output = metrics.render(snapshot).decode()
    assert 'sensitive-value' not in output and 'component="other"' not in output
    assert 'biziops_hotcheck_read_success{component="billing"} 0' in output
    assert 'biziops_hotcheck_accepted{component="billing"}' not in output
    assert 'biziops_hotcheck_duration_seconds{component="identity"} 0.235' in output
    with pytest.raises(KeyError):
        metrics.read_profile("unknown")
    data['identity']['read_success'] = 'bad\nmetric 1'
    snapshot.write_text(json.dumps(data))
    with pytest.raises(ValueError):
        metrics.render(snapshot)


def test_loopback_scrape_and_stale_snapshot(monkeypatch, tmp_path):
    snapshot = tmp_path / 'snapshot'
    monkeypatch.setattr(metrics, 'SNAPSHOT', snapshot)
    assert metrics.ADDRESS == ('127.0.0.1', 9787)
    snapshot.write_text(json.dumps({k: {'read_success': 0} for k in metrics.PROFILES}))
    with metrics.HTTPServer(('127.0.0.1', 0), metrics.Handler) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        def read(endpoint='/metrics', host='127.0.0.1:9787'):
            req = urllib.request.Request(f'http://127.0.0.1:{server.server_port}{endpoint}',
                                         headers={'Host': host})
            with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=2) as response:
                return response.read()
        try:
            assert b'biziops_hotcheck_read_success' in read()
            for arguments in [('/metrics?query=1',), ('/metrics','foreign.example')]:
                with pytest.raises(urllib.error.HTTPError) as err:
                    read(*arguments)
                assert err.value.code == 404
            os.utime(snapshot, (1,1))
            with pytest.raises(urllib.error.HTTPError) as err:
                read()
            assert err.value.code == 503
        finally:
            server.shutdown()
            worker.join(timeout=3)


def test_private_scraper_configs_match():
    vm = yaml.safe_load((BASE / 'vmagent.yaml').read_text())
    otel = yaml.safe_load((BASE / 'otel-collector.yaml').read_text())
    assert vm == otel['receivers']['prometheus/biziops']['config']
    assert vm['scrape_configs'][0]['static_configs'][0]['targets'] == ['127.0.0.1:9787']
    assert otel['service']['pipelines']['metrics/biziops']['exporters'] == ['otlphttp/biziops']
