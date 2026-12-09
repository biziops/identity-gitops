import os
import subprocess
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.parametrize('workflow', ['identity-access-reconcile.yml', 'static-release.yml'])
@pytest.mark.parametrize('reply,status,valid', [('no',1,True), ('yes',0,False), ('',1,False), ('no',2,False)])
def test_real_probe_loop_handles_only_expected_denial(tmp_path, workflow, reply, status, valid):
    value = yaml.safe_load((ROOT / '.github/workflows' / workflow).read_text())
    script = next(step['run'] for job in value['jobs'].values() for step in job.get('steps', [])
                  if 'for denied in ' in step.get('run', ''))
    start = script.index('for denied in ')
    end = script.index('\ndone', start) + len('\ndone')
    kubectl = tmp_path / 'kubectl'
    kubectl.write_text('#!/bin/sh\nprintf "%s\\n" "$PROBE_REPLY"\nexit "$PROBE_STATUS"\n')
    kubectl.chmod(0o755)
    env = dict(os.environ, PATH=str(tmp_path)+':'+os.environ['PATH'], TARGET_NAMESPACE='synthetic',
               PROBE_REPLY=reply, PROBE_STATUS=str(status))
    result = subprocess.run(['bash','-euo','pipefail','-c',script[start:end]], env=env, capture_output=True)
    assert (result.returncode == 0) == valid
