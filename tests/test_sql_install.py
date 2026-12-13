import os
from pathlib import Path
import shutil
import subprocess
import pytest


def test_empty_postgres_install_upgrade_and_restore():
    root=Path(__file__).resolve().parents[1]
    env=os.environ.copy()
    if not shutil.which('initdb'):
        dirs=sorted(Path('/usr/lib/postgresql').glob('*/bin/initdb'),reverse=True)
        if not dirs:
            if env.get('CI'):pytest.fail('PostgreSQL binaries required')
            pytest.skip('PostgreSQL binaries unavailable')
        env['PATH']=str(dirs[0].parent)+os.pathsep+env['PATH']
    subprocess.run(['bash','postgres/tests/check.sh'],cwd=root,env=env,check=True,timeout=90)
