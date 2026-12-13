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


def test_managed_tags_do_not_publish_customer_packages():
    root=Path(__file__).resolve().parents[1]
    script=(root/'operations/releases/version.py').read_text()
    assert "gh('release'" not in script
    assert "gh('workflow','run','static-release.yml'" in script
    workflows=root/'.github/workflows'
    assert not (workflows/'product-release.yml').exists()
    for name in ('version.yml','static-release.yml'):
        text=(workflows/name).read_text()
        assert 'gh release upload' not in text and 'contents: write' not in text
