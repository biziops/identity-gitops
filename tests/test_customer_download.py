from pathlib import Path
import subprocess
import pytest
from operations.releases import customer_download as cd


def test_nested_runtime_and_failure(monkeypatch):
    refs = list(cd.images({'spec': {'initContainers': [{'image':'a'}],
                                   'containers':[{'image':'b'}]}}))
    assert refs == ['a','b']
    monkeypatch.setattr(cd,'fetch',lambda ref: ref=='a')
    with pytest.raises(SystemExit):
        cd.check(refs)


def test_transfer_has_no_credentials(monkeypatch):
    digest='sha256:'+'a'*64
    def run(cmd,env,**kwargs):
        assert '--src-no-creds' in cmd
        assert cmd[-2]=='docker://docker.io/library/python@'+digest
        assert 'GITHUB_TOKEN' not in env and 'DOCKER_CONFIG' not in env
        assert not Path(cmd[-1][4:]).exists()
        return subprocess.CompletedProcess(cmd,0)
    monkeypatch.setattr(cd.subprocess,'run',run)
    assert cd.fetch('python:3.13@'+digest)
    assert not cd.fetch('python:latest')


def test_failure_precedes_first_mutation():
    workflow=Path('.github/workflows/static-release.yml').read_text()
    gate=workflow.index('customer_download.py bundle')
    assert gate < workflow.index('retire_legacy_runtime.py') < workflow.index('ssa_executor.py --apply-only')
    assert '|| exit 1' in workflow[gate:].splitlines()[0]


def test_catalog_structure_only():
    import re
    from operations.releases.catalog_schema import schema
    sql = schema().decode()
    assert re.findall(r'create table billing\.(\w+)',sql)==['services','price_versions','price_components']
    assert not re.search(r'(?im)^\s*(copy|insert|update|delete|grant|create function|alter role)\b',sql)
