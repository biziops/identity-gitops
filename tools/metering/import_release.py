"""Materialize a verified upstream wheel into the reviewed customer ConfigMap."""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import textwrap
import zipfile

ROOT = Path(__file__).resolve().parents[2]
REPO = "biziops/bifurcate"


def main(version):
    if not re.fullmatch(r'\d+\.\d+\.\d+', version):
        raise ValueError("expected stable package version")
    filename = f'bifurcate_collector-{version}-py3-none-any.whl'
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(['gh','release','download','v'+version,'-R',REPO,'-D',tmp,'-p',filename],check=True)
        wheel = Path(tmp) / filename
        subprocess.run(['gh','attestation','verify',str(wheel),'-R',REPO,
                        '--signer-workflow',REPO+'/.github/workflows/release.yml',
                        '--source-ref','refs/tags/v'+version],check=True)
        with zipfile.ZipFile(wheel) as package:
            data = package.read('bifurcate_collector.py')
        lock = dict(repository=REPO, version=version, wheel=filename,
                    sha256=hashlib.sha256(wheel.read_bytes()).hexdigest(),
                    module_sha256=hashlib.sha256(data).hexdigest())
    path = ROOT / 'clusters/re8ch/metering-runtime.yaml'
    raw = path.read_text()
    start = raw.index('  collector.py: |\n') + len('  collector.py: |\n')
    end = raw.index('  discovery.json:', start)
    raw = raw[:start] + textwrap.indent(data.decode(),'    ') + raw[end:]
    split = raw.index('\n---\n')
    deploy = re.sub(r'checksum/collector: [a-f0-9]+', 'checksum/collector: '+lock['module_sha256'], raw[:split])
    deploy = re.sub(r'app.kubernetes.io/version: [0-9.]+', 'app.kubernetes.io/version: '+version, deploy)
    path.write_text(deploy+raw[split:])
    Path(__file__).with_name('collector.lock.json').write_text(json.dumps(lock,indent=2)+'\n')
    subprocess.run([sys.executable,'operations/releases/compile_domain.py'],cwd=ROOT,check=True)


if __name__ == '__main__':
    main(sys.argv[1])
